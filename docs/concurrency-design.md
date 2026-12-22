# Feather Concurrency Architecture and Feasibility Study

Status: research and design study only. This document does not implement concurrency, worker pools, an async runtime, or an event-loop server. It does not add public API or change `PRD.md` commitments.

Verified toolchain and platform for this study:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
Windows Winsock2, loopback only
```

The study is limited to what Goose v2026.6 compiles or documents, what the current Feather source does, and what the isolated probes in section 3 measured. Unverified behavior is identified as such.

## 1. Executive Summary

Goose v2026.6 has a real, isolated worker-thread model, but not a shared-memory concurrency model. `thread_fn` programs run with separate stacks and copied globals and arguments. Values cross workers only through flat copies or typed queues. The language has no locks, atomics, memory orderings, condition variables, channels, async/await, futures, tasks, or runtime task scheduler. Programs using workers must be built with a real C compiler; `goose run` refuses them because TinyCC cannot place the thread-local storage used for worker stacks.

Threads and typed queues are technically usable from Feather, but they do not fit Feather's current server and application model without substantial new contracts:

- A `thread_fn` cannot be generic. Feather's router, middleware, and handler dispatch are compile-time generic over application-provided handler/middleware types and function values. A framework-owned generic worker cannot dispatch arbitrary application handlers. An application would need its own concrete `thread_fn` entry point or a new dispatch design.
- Workers receive copies of globals when spawned. Existing mutable application state, such as the REST example's in-memory data, is not shared between main and workers. Cross-worker state requires an explicit owner and message protocol.
- Worker lifecycle has no cancellation and no non-blocking status check. Cleanup must use sentinel messages, queues, and blocking `thread_wait`. Main returning kills still-running workers. Contained-worker abort isolation does not guarantee cleanup of external FFI resources.
- Every worker reserves data stacks by default at 2 GB each, with lazy commit, plus an 8 MB native stack. A full Feather pipeline worker in the probe needed 10 data-stack regions. Measured virtual address space was about 30 GB for one such worker, 256 GB for 12, and 1.26 TB for 64; private committed memory was about 13 MB, 125 MB, and 658 MB respectively. These are single-host snapshots, not benchmarks, but they show why unbounded thread-per-connection is not acceptable.
- `export fn` calls are restricted to the initializing Goose thread and must occur from a C host between Goose calls. Native C sidecar threads can synchronize private C data, but cannot call back into Goose.

The recommended direction, if concurrent connections are later approved, is a bounded single-thread event-driven I/O loop. A Goose-owned connection table and state machine would use non-blocking Winsock readiness through new transport primitives. This keeps one owner for application state, preserves compile-time handler/middleware dispatch, avoids thread copies and worker-generic limits, and makes total connection memory a function of an explicit connection cap. Its costs are substantial: new transport operations, a per-connection send/read state machine, per-slot deadlines, more failure-path tests, and the fact that a slow handler still blocks the single event-loop thread.

Thread-per-connection is not recommended. A fixed worker pool is feasible only as a later, explicitly bounded model for isolated or stateless work, with application-supplied worker entry points and separate state ownership. No concurrency API or PRD commitment is proposed in this study.

## 2. Verified Goose Capabilities

### 2.1 Worker execution model

- A worker entry point is a top-level `thread_fn name(params...) { ... }`. It must be declared at top level; a nested `thread_fn` is rejected.
- A `thread_fn` cannot have generic parameters. The compiler diagnostic is `thread_fn worker cannot be generic`.
- A generic function can still accept a concrete `thread_fn` as a compile-time function value and pass it to `thread_spawn`; this was verified with `fn spawn_and_collect<W>(...) { thread_spawn(W, ...) }`. This passes whichever concrete worker the caller supplies. It does not make the worker itself generic.
- Workers never share mutable memory. The compiler compiles a `thread_fn` and its callees as a separate program instance with its own data stacks, workspace, and globals.
- Worker parameters have no defaults. Parameters and queue elements must be flat: slices and references are rejected. A variable-size flat value is copied into a worker only with an explicit `copy(x)` at the spawn site.
- Mutable globals with references are rejected in any program reached by a `thread_fn`. A `let`/`const` global whose references lead only to static data is permitted read-only. At spawn, each worker receives a copy of the globals its program uses; later writes in main and in workers are isolated.
- No mutable memory is shared between the main program and workers or between workers. Goose therefore has no shared-data visibility or memory-ordering semantics; cross-worker transfer is limited to copied arguments/globals at spawn, typed queue messages, and `thread_wait`. The probes verified basic put/get behavior, not queue fairness or detailed ordering.
- `thread_spawn(worker, args...) -> i64` returns immediately with a monotonically increasing worker ID that is never reused. Native threads are detached.
- `hardware_threads() -> i64` reports a worker-count hint capped by data-stack address-space capacity. It returned `12` on the test host. It is not a CPU benchmark or a substitute for an explicit Feather limit.

### 2.2 Lifecycle, waits, and containment

- A worker's return releases its copied arguments, stack block, all reserved/committed data-stack regions, and active-worker record, whether or not anyone waits. Normal completed workers retain no per-worker native handle or record.
- `thread_wait(id) -> bool` blocks until the worker has ended and its storage is released. Repeated waits on a completed ID return immediately. A normal worker returns `true`.
- `thread_wait(id, msg) -> bool` appends a contained worker's abort message to a growable `u8` array. Only the first such wait receives the message and source location; later waits append nothing. The message is exactly what the abort would print after `goose runtime error: `.
- `thread_spawn_contained(worker, args...) -> i64` starts a worker whose failed check or `abort(msg)` ends only that worker. `thread_wait` returns `false` for an aborted contained worker. The program and other workers continue.
- Containment is limited. A worker spawned by a contained worker with ordinary `thread_spawn` is not contained. Guard-page/data-stack overflow, native stack exhaustion, `exit(code)`, main-thread aborts, and runtime-internal failures still end the program. Resources opened through `extern fn` stay open on worker abort, so containment alone is not an exactly-once cleanup mechanism for FFI resources such as sockets.
- Workers still running when `main` returns are killed. There is no worker cancellation API, no try-wait, no worker registry, and no non-blocking completion status. A negative or never-issued ID, or a worker waiting for itself, aborts with a runtime diagnostic (documented behavior; not separately probed here).
- Native worker threads never share Goose stacks. Each worker reserves a native stack of `GS_THREAD_STACK` bytes (default 8 MB) where the system default is smaller, committed as it grows.

### 2.3 Values, queues, and communication

- Typed queues are the only general cross-worker message mechanism. Conceptually there is one queue per flat element type for the whole program, not a handle or channel per queue instance.
- `qput(v) -> bool` copies `v` into the queue for `v`'s type. It never blocks and returns `false` immediately, queueing nothing, when that type's queue has reached its limit.
- `qget<T>() -> T` blocks until an element of type `T` is available. `qget<T>(ms) -> T, bool` waits at most `ms` milliseconds; timeout returns `T`'s zero value and `false`. `qpoll<T>() -> T, bool` takes an available element or returns zero and `false` immediately.
- `qlimit<T>(n)` sets the maximum number of queued messages for `T`. A queue has no limit until `qlimit` gives it one. Lowering a limit below the current count keeps existing messages and refuses new puts until the count is below the new limit. A limit of zero or less aborts at runtime.
- Queue values are copied on put and get; queued messages survive their sender's exit. Queues allocate storage outside data stacks.
- A statement call `qput(v);` discards the `bool` and silently ignores a full-queue refusal. Any bounded design must check the return value.
- The queue type is the element type, including enum/variant distinction. Two unrelated protocols using the same element type share one queue unless they use distinct types.
- There are no channels, channel handles, select expressions, or per-worker queue endpoints.

### 2.4 Coroutines

- `coro fn` is experimental and stackless. A coroutine frame is a fixed-size value stored where the programmer puts it; `resume(frame)` advances to the next `yield` or completion, and `result(frame)` reads the return after completion.
- There is no scheduler and no hidden allocation. The resumer decides when to run a frame.
- Frames cannot hold growable arrays live across a yield, pending `defer`s, or arbitrary variable-size state. The restrictions are unsuitable for using coroutines as per-connection buffered state machines without a separate storage owner.
- Coroutines are not async/await, futures, or tasks. There are no async functions, awaits, runtime task spawners, executors, cancellation tokens, or timer services.

### 2.5 Native C sidecar and exports

- C can create and join native Windows threads and use Win32 synchronization (for example `CreateThread`, `CRITICAL_SECTION`, `WaitForMultipleObjects`) on private C data. It must not call Goose code from those threads, retain Goose slices or pointers after a call, or store mutable global state in the transport.
- `extern fn` calls pass flat values and/or borrowed byte slices for the duration of the call. The C transport still has no heap allocation and no retained pointers.
- `export fn` calls from a Goose program that calls into C before returning abort at runtime. The observed diagnostic was: `goose runtime error: export fn goose_add was called by C that Goose code called, before it returned; only a C host may call an export, between its calls into Goose`.
- In a C-hosted standalone build, a Goose program can spawn a Goose worker during `goose_init`, but a foreign C thread calling an `export fn` aborts: `goose runtime error: exported functions must be called on the thread the program started on (goose_init's)`.
- Therefore C-native threads and exports are not a backdoor for running Goose HTTP logic concurrently.

### 2.6 Build and stack runtime

- `goose check` typechecks only. A program using threads must be built with `goose build` and a real C compiler; `goose run` refuses with: `JIT mode does not support threads yet (TinyCC cannot place thread-local storage in an in-memory run); compile with -o and a C compiler instead`.
- Relevant documented runtime settings:

| Setting | Default | Meaning |
| --- | --- | --- |
| `GS_STACK_RESERVE` / `--stack-reserve` | 2 GB | Address space reserved per data stack; committed as used |
| `GS_THREAD_STACK` | 8 MB | Native stack reserved per worker thread |
| `GS_STACK_GAP` | 1 MB | Unmapped guard gap after each data stack |
| `GS_STACK_BUDGET` | 32 TB | Planning budget used to cap `hardware_threads()`; not enforced |
| `GS_MAX_STACKS` | 1024 | Maximum data stacks one thread program may use; compile-time limit |
| `--stacks` | off | Reports per-program data-stack counts, worker region counts, and the resulting worker cap |

### 2.7 Unsupported or unavailable capabilities

| Capability | Verified status |
| --- | --- |
| Shared mutable memory between workers | Not supported by language design; worker globals and arguments are copies |
| Mutexes, rwlocks, atomics, memory orderings, condition variables | Not in the language or standard library; name probes fail |
| Channels and select | Not in the language; typed queues are the supported mechanism |
| Thread-local storage declarations | No source-level TLS syntax; TLS is runtime-internal for worker stacks |
| `async`/`await`, futures, tasks, runtime executors | Not in the language; syntax/name probes fail |
| Generic or nested `thread_fn` | Rejected by compiler |
| Non-flat worker parameter/global | Rejected by compiler for slices and references |
| JIT execution of thread programs | Rejected by `goose run`; use `goose build` |
| Foreign-thread calls into Goose or export functions | Rejected at runtime; exports are initial-thread and host-call-bound |
| C-native thread pool invoking Goose handlers | Not supported by FFI/lifetime and thread rules |
| Scheduler/select/readiness primitives in Goose or its stdlib | Not present; C transport currently has internal blocking operations and a `select`-based receive deadline only |

The installed standard library contains no concurrency/sync package: the directory lists `base64`, `binary`, `csv`, `dictionary`, `exception`, `ffi`, `json`, `mat`, `math`, `os`, `quat`, `regex`, `slice_pool`, `slot_pool`, `std`, and `vec` modules.

## 3. Compiler Probe Results

All probes were created in an isolated temporary directory outside the repository and compiled with the CLANG64 compiler. Supported probes were checked, built, and run; unsupported probes were checked and the diagnostics recorded. The temporary directory and generated executables were removed before finishing. No probe source or binary is part of the repository.

### 3.1 Supported probes

| Probe | What it exercised | Observed result |
| --- | --- | --- |
| `probe_threads.goose` | Basic worker spawn, arguments, `hardware_threads`, repeated wait, queue return | `main hw=12`, `worker seed=7 hw=12`, `wait=true wait_again=true`, `sum=499500 wait=true` |
| `probe_queues.goose` | `qlimit`, full `qput`, blocking/timed `qget`, `qpoll`, copy semantics, worker request/result, sentinel exit | `limit_puts=true,true,false`; `drained=10,20 miss=false zero=0`; `copy=100 original=999`; `put4=true put5=true`; `done=4:80,5:100`; `wait=true`; `empty=false zero=0` |
| `probe_contained.goose` | Normal and aborted contained workers, abort message capture, second wait | `good_ok=true r=42`; `bad_ok=false again=false msg_len=39 msg2_len=0`; message `assert failed (probe_contained.goose:8)` |
| `probe_globals.goose` | Global isolation between main and worker | `main_before=10`; `worker_seen=15 main_after=10`; `main_final=11` |
| `probe_coro.goose` | Coroutine yields, resume values, and result | `yield=0`, `yield=1`, `yield=4`, `yield=9`; `total=15 true 0 false result=15` |
| `probe_worker_dispatch_top.goose` | Concrete generic function value in top-level worker | Output `42` |
| `probe_nested_generic_capture.goose` | Nested function capturing a compile-time generic function value | Output `43` |
| `probe_spawn_generic.goose` | Generic function spawning a concrete worker passed as a compile-time function value | Output `42` |
| `probe_worker_feather.goose` | Full Feather parse -> route/match -> middleware/handler dispatch -> checked serialize inside a worker with concrete app functions | Output `59`; build and run passed |
| `probe_header.goose`, `probe_request.goose`, `probe_response.goose`, `probe_params.goose`, `probe_router.goose` | Passing Feather values to workers | Header/request/response/router passed with `copy(...)`; `RouteParams` crossed directly. Representative outputs: header `6`, request `1`, router `1`, response `0` (empty headers) |
| `probe_queue_request.goose` | Queueing and retrieving a parsed `HttpRequest` | `put=true headers=1 target_len=2` |
| `probe_copy_isolation.goose` | Worker mutating a copied `HttpRequest` and adding a header | `before=2 worker_headers=3 main_headers=2 body_len=0`; main copy unchanged |
| `native-probe` | C sidecar using `CreateThread`, `CRITICAL_SECTION`, and `WaitForMultipleObjects` on private C data, called directly and from a Goose worker | Strict C compilation `-std=c11 -O2 -Wall -Wextra -Werror -c` exit 0; output `main_native=4000`, `worker_native=2000` |
| `export-probe` | C helper called by Goose main before Goose returned, attempting to call an export | Printed `direct=42`; exit 1 with the export-before-return runtime error quoted in section 2.5 |
| `export-host` | Standalone C host with `goose_init`, Goose worker, then foreign-thread export call | Goose worker ran (`worker=1 wait=true`); exit 1 with the initial-thread export runtime error quoted in section 2.5 |

Representative Feather type results show that the HTTP, response, router, and request values are transferable as self-contained copies; references and slices are not. The transfer is a real copy, not shared storage.

### 3.2 Stack report for a Feather worker

`goose build probe_worker_feather.goose --cc <clang64> --stacks` reported:

```text
data stacks: 2 GB reserved per stack, 1 MB guard gap, 32 TB budget: 16376 regions, GS_MAX_STACKS 1024
main program: 2 data stacks + 0 global stacks = 2 regions
worker `worker`: 9 data stacks + 1 argument and global stacks = 10 regions
thread cap: 1637 workers ((16376 - 2) / 10), what hardware_threads() reports at most
```

The stack-region cap is address-space planning, not a recommendation or proof that 1,637 Feather workers are practical. The measured address-space cost is in section 8.

### 3.3 Build-mode probe

`goose check probe_threads.goose` succeeded, and `goose build probe_threads.goose --cc <clang64>` produced a runnable executable. `goose run probe_threads.goose --cc <clang64>` exited 1 with:

```text
JIT mode does not support threads yet (TinyCC cannot place thread-local storage in an in-memory run); compile with -o and a C compiler instead
```

### 3.4 Rejected constructs and diagnostics

| Probe construct | Diagnostic (representative exact text) |
| --- | --- |
| `mutex()` | `error: unknown function: mutex` |
| `rwlock()` | `error: unknown function: rwlock` |
| `atomic_new(...)` | `error: unknown function: atomic_new` |
| `condvar()` | `error: unknown function: condvar` |
| `channel<i64>()` | `error: unknown function: channel` |
| `future_new<i64>()` | `error: unknown function: future_new` |
| `task_spawn(...)` | `error: unknown function: task_spawn` |
| `async fn` | `error: top-level declaration expected, found 'async'`; later `await` also failed to parse |
| `thread_local var` | `error: top-level declaration expected, found 'thread_local'` |
| `thread_fn worker<F>` | `error: thread_fn worker cannot be generic` |
| Nested `thread_fn` | `error: thread_fn must be declared at top level` |
| `thread_fn worker(s: u8[:])` | `error: thread_fn parameters must be flat (§11.2), not u8[:]` |
| `thread_fn worker(x: i64&)` | `error: thread_fn parameters must be flat (§11.2), not i64&` |
| Non-flat global `view: u8[:]` reached by worker | `error: thread programs may access only flat globals, and \`let\` globals whose references lead only to static data (§11.2): view holds references and is a var (reached from thread_fn worker)` |
| Variable-size worker argument without `copy` | `error: req is not fixed-size and is not copied implicitly (§4.1): pass copy(req) for a copy, or bind it by reference` |
| Explicit `worker<F>` in `thread_spawn` | `error: expression expected, found ','` (the declaration-time generic-worker error is the clearer rule) |

These name probes establish that the specific constructs are absent in Goose v2026.6; the language specification additionally states the absence of locks, atomics, and memory orderings by design.

### 3.5 Probe limitations

The probes did not verify:

- Socket operations or socket close/accept calls from multiple Goose workers. The native probe used only private C counters and synchronization, not Winsock sockets.
- Worker spawn failure, OS thread exhaustion, or behavior under high queue contention.
- Queue ordering/fairness or throughput; only basic FIFO-like put/get behavior and limits were exercised.
- Invalid/self `thread_wait`, zero/negative `qlimit`, and forced native-stack overflow (these are documented runtime behaviors).
- Any non-Windows platform or Goose version other than v2026.6.

## 4. Alternatives

### 4.1 Thread-per-connection

A main accept loop accepts one socket and immediately starts a worker for that connection. The worker owns connection receive/parse/dispatch/serialize/send/cleanup, closes the socket, and returns. The main loop needs a bounded active-worker count and a completion path before accepting more connections.

Advantages:

- Natural mapping to the existing blocking per-connection handler and connection cleanup helpers.
- Uses isolated worker stacks/globals, so Goose-level data races from HTTP state do not occur.
- Multiple CPU cores can run handlers in parallel if application work is CPU-bound.

Blockers and costs for Feather:

- The worker needs application handler/middleware dispatch. `thread_fn` cannot be generic, and function values cannot be stored in router fields or passed as runtime worker arguments. Each application would need its own concrete top-level worker declaring its handler/middleware enums and passing concrete functions to `dispatch_request`. The framework cannot provide one generic worker for all applications under this compiler.
- Mutable globals in the worker are private copies. Existing application state held in globals (including in-memory state in examples) is not visible to main or other workers. Changes are lost or split across workers. Shared state requires an explicit owner and queue protocol.
- Unbounded `thread_spawn` per accepted connection is not acceptable for resource usage: each Feather worker used 10 data-stack regions in the probe, and 64 workers reserved about 1.26 TB of virtual address space on this host.
- Even with an admission cap, the main loop needs a bounded completion mechanism. `thread_wait` blocks and there is no try-wait; a completion queue plus ID table is needed. Accepted sockets waiting for a slot need a bounded policy (stop accepting, close/reject, or bounded wait queue); blocking `accept` already complicates clean shutdown.
- Containment does not guarantee closing sockets or other FFI resources if a worker aborts. Worker-owned exactly-once socket close is therefore not proven under abort. Cross-worker Winsock handle ownership and `tcp_cleanup` ordering are unverified.
- Shutdown needs a stop protocol and waits for all workers before `tcp_cleanup`; main returning kills running workers and can leave OS resources unclean. Existing `listen_config` has no graceful signal shutdown.

Verdict: not recommended as a Feather server model. It turns an elegant sequential state model into per-application worker shims, moves app state semantics, and creates hard resource/cleanup problems without adding a safe default.

### 4.2 Fixed worker pool

A main thread accepts connections and enqueues bounded flat jobs for a fixed number of long-lived workers. Workers take jobs from a typed queue, process them, and return results or close connections. The pool size is fixed at startup; a job queue limit bounds pending work; workers stop on sentinel jobs and are joined with `thread_wait`.

Advantages:

- Bounds native thread count and avoids per-connection thread creation.
- Typed queues, copied messages, and non-blocking `qput` give a simple backpressure primitive if every queue is explicitly limited.
- Persistent workers keep their own copied globals across jobs, which can be useful for isolated per-worker caches or CPU work that does not need coherent shared state.
- `hardware_threads()` can inform a starting size, subject to an explicit Feather maximum and stack-budget measurement.

Blockers and costs:

- The generic-worker problem remains. A framework worker cannot be generic over application handler/middleware types and compile-time function values; the application must supply a concrete worker entry or a dispatch layer. A generic framework helper could receive a concrete `thread_fn` as a compile-time function value, but it cannot define the worker body generically for arbitrary app handlers.
- Worker globals are still copies per worker, not shared with main or other workers. A coherent mutable store needs a dedicated owner worker or the event-loop owner, with all mutations sent as flat messages and all reads served by messages. That is an actor/service architecture, not transparent migration of existing handlers.
- Job types and queues are global per element type. Distinct protocols need distinct flat message types. Queue limits count messages, not bytes, so large HTTP payloads require careful message design or fixed-size records.
- Ownership of the accepted socket must be explicit. If workers both read and send on a connection, an abort can bypass close cleanup. If main owns all socket I/O and workers only process requests/responses, queues add copies and handoff latency, and each request/response may traverse two queues.
- No non-blocking worker completion notification exists outside queues. Lifecycle still relies on sentinels, queue completion messages, and blocking waits. There is no cancellation or worker replacement primitive.
- A worker pool parallelizes handler CPU work but still needs an accept strategy and connection timeout model. It does not solve keep-alive, graceful shutdown, or total handler deadlines, which remain separate scope decisions.

Verdict: conditionally feasible for a later isolated work model, not recommended as the first core server concurrency architecture. It would need a concrete app worker contract, queue limits and total byte budgets, a state-ownership design, cleanup rules, and extensive failure tests.

### 4.3 Single-thread event-driven I/O loop

One Goose thread owns the listener, a bounded table of connection slots, and all application state. C exposes non-blocking Winsock operations and a readiness wait (for example, `select` or `WSAPoll`-based primitives restricted to socket readiness and byte movement). For each slot, Goose tracks:

- The connection handle and lifecycle state (reading, dispatching, sending, draining, closing).
- A bounded request buffer, incremental `parse_request` calls, and the per-slot absolute request-read deadline.
- A response buffer and pending-send state so a slow reader does not block other slots.
- Per-slot send/drain deadlines and bounded cleanup rules.
- A fixed maximum connection count plus admission/backpressure behavior when full.

When a request parses completely, the event-loop thread calls the existing compile-time `dispatch_request`, middleware, handler, and checked serializer directly. When done, it queues bytes for non-blocking sending and closes after completion, failure, or deadline. Handler and middleware execution remains synchronous on the loop thread; no Goose worker or queue is needed for the basic model.

Advantages:

- Preserves a single owner for all mutable application state and for every connection, eliminating data races and cross-worker global-copy surprises.
- Preserves existing compile-time generic handler/middleware dispatch without an application worker entry or function-value workaround.
- Avoids Goose worker TLS, per-worker stack reservations, queue copies, and build-mode restrictions attributable to threads.
- Keeps HTTP parsing, validation, routing, middleware policy, deadlines, and cleanup in Goose; C remains limited to socket readiness and byte movement.
- Connection concurrency is explicitly bounded by configuration and compile-time limits, with predictable per-slot memory.

Costs and risks:

- Requires new transport capabilities: non-blocking mode, readiness waits over a bounded handle set, and partial-send tracking. The current blocking accept/recv/send helpers are insufficient.
- Requires a substantial server refactor from one blocking connection function into per-slot state machines while preserving all current cleanup, deadline, `413`, drain, and serialization guarantees.
- A slow or CPU-heavy handler still blocks the single loop thread. Existing request deadlines cover request reception only; aggregate handler/serialization/send deadlines remain a separate decision. True handler CPU parallelism would require a later isolated-worker design.
- `select` has descriptor-set limits on Winsock unless carefully configured; `WSAPoll`/other readiness choices have their own platform semantics and must be tested. Overlapped I/O/IOCP would add native threads, buffers, and completion handling to C and is a separate architectural decision.
- Per-slot buffer memory grows with `max_connections × per-connection limits`; defaults must be chosen from measurement, not invented.
- The event loop must handle fairness, starvation, partial writes, peer resets, connection-table cleanup, and repeated init/cleanup with deterministic tests.

Verdict: recommended first architecture if bounded concurrent connections are approved. It is the only alternative that preserves Feather's current single-owner state model and generic dispatch while staying inside Goose's verified language constraints.

### 4.4 Rejected shortcuts

- A C-native thread pool that calls Goose handlers is incompatible with the FFI/thread rules and export thread affinity.
- An async/await or task runtime does not exist in Goose, and adding a runtime would exceed the minimal C sidecar boundary.
- Coroutine frames cannot hold growable per-connection buffers across yields and have no scheduler, so they do not replace an event loop or async runtime.
- Keep-alive, pipelining, TLS, HTTP/2, accept timeouts, and signal-driven shutdown remain independent non-goals and are not enabled by any option above.

## 5. Comparison Matrix

| Criterion | Thread-per-connection | Fixed worker pool | Single-thread event loop |
| --- | --- | --- | --- |
| Parallel CPU execution | Yes, one worker per connection | Yes, fixed worker count | No; I/O concurrency only |
| Shared mutable state | None; worker globals are copies | None; per-worker globals are copies | Single-owner state; no synchronization needed |
| Handler/middleware dispatch | App must supply concrete non-generic `thread_fn` | Same; app worker shim needed | Existing generic dispatch works unchanged |
| Existing global application state | Incoherent/lost across copies | Incoherent across workers; needs owner service | Preserved in loop owner |
| Connection concurrency bound | Unbounded unless admission table added | `workers + bounded queue` | Fixed connection table |
| Backpressure primitive | Must build admission + completion handling | `qlimit` + checked `qput`; account bytes separately | Refuse/close at connection cap; bounded per-slot buffers |
| Thread runtime / TLS requirement | Yes; `goose build` required | Yes; `goose build` required | No Goose threads; existing C sidecar build path |
| Resource profile | Very high per active connection; measured 10 regions/worker for full pipeline | Fixed per worker plus queue memory | Fixed per connection slot; no per-worker stacks |
| Cleanup under error/abort | Complex; FFI socket cleanup not guaranteed by containment | Complex; cross-thread ownership and abort leak risk | Single-thread cleanup path; easier to prove exactly-once close |
| Shutdown | Stop protocol + blocking waits before `tcp_cleanup` | Sentinels + blocking waits; queue drain | Stop accept, drain/close slots, then `tcp_cleanup` |
| Main implementation risk | Worker dispatch + admission + lifecycle + app-state break | Worker dispatch + queue ownership + app-state break | New non-blocking transport + slot state machine + deadline tests |
| Recommendation | Reject | Defer as isolated/stateless track only | Prefer if concurrency is approved |

## 6. Feather Impact

No component is changed by this study. The table records what each existing component would need under the models above.

| Component | Current role | Impact and required work (proposed, not implemented) |
| --- | --- | --- |
| `src/http.goose` | HTTP types, validation, parser, serializer | Parser/serializer logic is usable by workers and by a loop. `HttpHeader`, `HttpRequest`, and `HttpResponse` are flat values but variable-size; passing them into a worker requires explicit `copy(...)`, and queueing them copies contents. They contain no shared references, so worker copies are safe. An event loop needs per-slot request/response storage and can reuse incremental parser status and checked serializer unchanged. No new locks or shared mutable caches. |
| `src/router.goose` | Route storage/matching, params, query parser, middleware tags | `Router` and route tags can be copied to a worker with explicit `copy(...)`; `RouteParams` crosses directly. Middleware/handler function values remain compile-time generics and cannot cross workers. Event-loop dispatch can reuse matching and params on the owner thread unchanged. A worker dispatch requires application concrete handlers or a new dispatch contract. |
| `src/server.goose` | `ServerConfig`, connection receive/parse loop, deadlines, send/drain/close cleanup | `ServerConfig` is fixed-size configuration data and pure validation helpers are reusable. Current `handle_http_connection_config_with` is a blocking, single-connection function and must be split into per-slot states for event-driven I/O. Thread models could call it per worker only after resolving handler dispatch and socket ownership; abort cleanup would still need an explicit policy. Existing guarantees (validated config, total receive deadline, zero bytes on serializer failure, bounded drain, exactly-one close) must be re-proven per model. New concurrency settings would be additive, explicitly validated config fields after approval; no names/defaults are committed here. |
| `src/app.goose` | Dispatch lifecycle, middleware order, routed connection and listen loops | `dispatch_request` is reusable on a single loop thread because it already calls compile-time handler/middleware function values and acts on caller-owned request/response/router values. A worker cannot be a generic framework worker over those values under Goose v2026.6. `listen_config` blocks in `tcp_accept` and serves one connection through completion; concurrent models need a new serving loop/API while preserving `listen` and `listen_config` compatibility wrappers. Shutdown/cleanup ordering changes require explicit approval. |
| `src/tcp.goose` | Goose FFI declarations and transport error constants | Thread models need no new declarations solely to pass handles, but socket use from worker threads and cross-thread close are unverified and need probe/test evidence. Event-loop support needs new non-blocking/readiness declarations, handles, and error mappings. All remain experimental transport APIs until classified. |
| `src/tcp_transport.c` / `.h` | Blocking Winsock listen/accept/recv/send, select-based receive deadline, shutdown/close, timers | Event-driven I/O requires non-blocking sockets, bounded readiness waiting, and partial-send-compatible primitives. C must continue to do only socket lifecycle and byte movement: no HTTP parsing, no allocation, no retained Goose pointers/slices, no mutable global state, and caller-owned handles/arrays. IOCP or overlapped completions would introduce C-side queues/threads and must be treated as a larger boundary change. Thread models require exactly-once handle ownership rules before any worker closes a socket. |
| `src/feather.goose` / `src/feather.build` | Package entry point and native sidecar | Entry point remains unchanged. Build sidecar continues to compile the C transport and link `ws2_32`; no external dependencies or package manager files. New transport functions can stay in the same C sidecar. |
| `examples/` and `tests/` | Sequential HTTP, routing, REST, transport, reliability tests | No existing tests exercise concurrent connections, cross-thread sockets, queue backpressure, worker shutdown, or event-loop behavior. Future work needs new assert/C tests and multi-client loopback scripts for interleaving, partial reads/writes, deadlines, disconnect/reset, connection cap, queue limits, worker abort/join, and repeated init/cleanup. Existing examples assume single-owner globals (for example REST in-memory state) and must not silently gain concurrency semantics. |
| `docs/public-api.md`, `README.md`, `PRD.md` | Public classification, tested scope, product requirements | No API changes here. Any future concurrency API must be classified and documented; product scope/PRD changes and new defaults require explicit approval, not this design study. |

## 7. Ownership and Synchronization Model

Any future model must preserve these ownership and synchronization invariants.

1. **One owner per mutable value.** A connection slot (event loop) or a worker owns its request, response, parsing state, and application-visible data. Nothing has two writers. Goose has no locks or atomics to repair shared mutation, so shared mutable state is forbidden by construction.
2. **Cross-thread transfer is by copy.** Only flat values may cross a thread boundary, with explicit `copy(...)` for variable-size values passed to `thread_spawn`. A queue owns its queued copies; a receiver gets its own copy. No Goose slice, reference, stack pointer, or C pointer to Goose storage crosses a worker boundary.
3. **Dispatch stays with compile-time function values.** Handler and middleware tags plus `HandlerF`/`MiddlewareF` dispatch live in the program instance that has the concrete functions. In an event loop this is the loop thread. In a worker model the application must supply a concrete top-level worker that names its own handler types/functions; a framework worker cannot be generic. Function values never enter queues or runtime data.
4. **Globals are per-instance copies.** Mutable globals are not a coordination mechanism. A worker's copy is initialized at spawn and remains private. If a feature needs shared application state, assign a single owner (loop thread or dedicated state owner worker) and mutate it only through explicit request/result messages; do not silently rely on globals being shared.
5. **Socket ownership is exclusive.** The listener is owned by the accept loop and closed once before `tcp_cleanup`. Each accepted connection handle has exactly one owner at a time: an event-loop slot, or a worker after explicit transfer. Ownership moves by `u64` value, never by pointer. No owner calls `tcp_cleanup`; cleanup runs only after all connection owners have closed and all workers have been joined. Containment does not replace FFI resource cleanup.
6. **Worker lifecycle is explicit.** The spawner records every worker ID it needs to join. Workers stop only by returning or receiving a stop message; they cannot be cancelled. Shutdown sends stop work, drains queues, waits for every worker with `thread_wait`, and only then closes listeners and calls `tcp_cleanup`. `thread_wait` is never called from the worker on itself, and main does not return with live workers.
7. **Queues are bounded and checked.** Every queue type used for production work gets a `qlimit<T>(n)`. Every `qput` that matters checks its `bool` result and applies a defined overload policy; `qput(v);` is not acceptable for backpressure. Distinct message types represent distinct logical channels. Queue limits account for message count; large variable-size payloads need an additional size/copy budget.
8. **C stays at the socket boundary.** C receives borrowed slices only for the duration of a call, retains no Goose pointers, allocates no heap memory, and keeps no mutable global state. Native C threads may synchronize private C state only; they never call Goose or export functions. Import/export thread affinity is a hard boundary, not an implementation detail.
9. **Deadlines and cleanup have one path.** A connection's user-visible failure follows one cleanup path that preserves the primary error, performs bounded half-close/drain where allowed, and closes exactly once. In an event loop each slot needs explicit states so no path can leave a handle open, double-close, or let a slow sender block another slot. Timed-out sockets close without retrying writes/reads.
10. **No shared-memory synchronization primitives are invented.** Because Goose provides no locks, atomics, or memory orderings, Feather cannot safely share mutable memory with C workers or Goose workers. Adding such a primitive would require a language/runtime design change, not a framework helper.

Resource ownership summary:

| Resource | Owner | Handoff rule | Cleanup |
| --- | --- | --- | --- |
| Listener handle | Accept loop / event-loop owner | Never enters a queue or worker | Close once before `tcp_cleanup` |
| Accepted connection handle | Exactly one worker or loop slot | Move as `u64` with explicit lifecycle state | Shutdown/drain as allowed, then close once |
| Request/response/parser buffers | Connection slot or worker | Copy as flat value; no retained slices/references | Released with owner/slot; no shared pointer |
| Router/config | Main or copied worker state | `copy(...)` for variable-size router; fixed config value copy | Owner lifetime; never mutated across owners |
| Worker ID / completion message | Spawner control state | Monotonic ID stored by spawner; completion via flat queue message or wait | `thread_wait` before shutdown; repeated wait allowed |
| Queue message | Queue until received, then receiver | Copied in and out; flat type only | Consumed/overwritten by receiver; sender exit irrelevant |
| Application mutable state | One designated owner | Accessed via flat request/result messages in worker models | Owner lifetime; no cross-worker alias |

## 8. Resource Management

### 8.1 Existing bounds to preserve

Feather's existing runtime limits must remain enforced per connection or per slot and must not be multiplied without an explicit total bound:

- Request and response limits are capped at 16,384 bytes each; HTTP body at 8,192 bytes; request target at 2,048 bytes.
- Route parameters: 8; query parameters: 32; middleware: 16.
- Post-error drain: at most 64 KiB, 8 reads, and 100 ms per read; best effort only.
- C transport allocates no heap memory and retains no Goose pointers.

A concurrent server must add an explicit total budget: for example, a connection table of `max_connections` slots with bounded per-slot request/response storage implies a worst-case memory ceiling proportional to `max_connections × bounded per-slot storage`. It must validate configuration before accepting connections and define behavior when the table or queue is full. No numeric default values are chosen in this study; they require measurement and product approval.

### 8.2 Thread and queue budgets

- Each worker's data-stack reservation defaults to 2 GB virtual address space per data stack, committed on use, with a 1 MB guard gap. Each worker also reserves an 8 MB native stack where the host default is smaller.
- `GS_STACK_BUDGET` (32 TB default) only plans the `hardware_threads()` cap; it is not enforced. `GS_MAX_STACKS` (1024) is a compile-time per-program stack limit. `--stacks` must be run for every worker implementation because simple workers and full Feather pipeline workers need very different stack counts.
- A full Feather pipeline worker in probe `probe_worker_feather.goose` needed 9 data stacks + 1 argument/global region = 10 regions. `--stacks` reported a hard address-space cap of 1,637 such workers, not a practical target.
- Typed queues allow unbounded message counts until `qlimit<T>(n)` is called. Limits bound count, not bytes; queue elements with variable-size payloads can be large. Queue storage is runtime-allocated outside data stacks. Checked `qput` refusal is the only backpressure signal and is non-blocking.
- Worker IDs are monotonic and never reused; completion queues or ID tables must account for this. Normal completed workers release their storage without a wait, but a waiter still needs the ID; contained abort messages are retained until the first `thread_wait(id, msg)`.

### 8.3 Measured resource snapshot

A full Feather pipeline worker (`probe_worker_scale.goose`: initialize a router, parse one request, dispatch with concrete handler/middleware, serialize one response, then wait on a queue) was spawned in N copies. Process metrics were sampled about 0.8 seconds after the spawn line on the test host (`hardware_threads()` returned 12). Values are a single snapshot including process baseline and OS accounting; they are not throughput, latency, or capacity guarantees.

| Feather workers | Working set | Private committed memory | Virtual address space |
| --- | --- | --- | --- |
| 1 | 3.88 MB | 12.84 MB | 30,915.86 MB |
| 12 | 6.52 MB | 125.45 MB | 256,393.86 MB |
| 64 | 19.00 MB | 657.73 MB | 1,322,289.86 MB |

Even though most reserved address space is not resident, the per-worker virtual reservation and private commit make unbounded thread-per-connection unsuitable. The measured values do not establish a safe pool size; any worker-pool default requires a defined host assumption and load testing.

### 8.4 Resource strategy for the recommended loop

- Bound `max_connections` explicitly and reject or defer new connections when full without blocking the loop indefinitely. The rejection policy must be specified and tested.
- Reuse the existing compile-time request/response limits per connection slot; validate the total worst-case memory budget before serving.
- Keep per-slot receive and send deadlines independent; extend the current absolute request-read deadline model to a per-slot state machine without letting receive progress extend the total request-read deadline.
- Preserve bounded drain per slot. A slow client must not prevent other slots from making progress.
- Do not run HTTP work inside C. Readiness waiting must operate on bounded caller-owned handle arrays without retained Goose memory, dynamic allocation, or mutable global state.
- Recognize that synchronous handlers still occupy the loop thread; per-request handler time is not bounded by the current request-read deadline. Either document that limitation or require a separate approved deadline/worker decision.

## 9. Recommendation

1. **Do not implement concurrency from this study.** Concurrency remains a non-goal in `PRD.md`; no API, default, or behavior change is authorized here.
2. **If concurrent connections become an approved requirement, design and build a bounded single-thread event-driven I/O loop first.** It keeps one owner for application state, preserves Feather's generic compile-time dispatch, avoids Goose worker genericity and global-copy semantics, and gives a clear memory/resource ceiling.
3. **Do not use unbounded thread-per-connection.** It conflicts with Goose's per-worker stack reservations, creates unbounded native thread/resource growth, requires app-specific worker shims, and complicates cleanup under abort.
4. **Treat a fixed worker pool as a deferred isolated-work option, not the core HTTP server.** Revisit only when there is a measured need for CPU parallelism that the single loop cannot meet. Any such work must require: a concrete application-provided worker entry (or an approved dispatch contract), a single owner for mutable application state, bounded queue limits and byte budgets, an explicit socket ownership rule, a shutdown/sentinel protocol, and tests for abort/cleanup behavior. `hardware_threads()` is an input, never the only limit.
5. **Keep unrelated protocol features out of scope.** Do not bundle keep-alive, pipelining, TLS, HTTP/2, accept timeouts, signal shutdown, or POSIX support into a concurrency change; each needs its own architectural decision.

Decision guide:

| If the product requirement is... | Recommended response |
| --- | --- |
| One request per connection on loopback, sequential service acceptable | Keep current sequential server |
| Many idle/slow clients, bounded connection memory, handlers remain single-owner | Approve and design single-thread event loop |
| CPU-heavy handlers or parallel computation needing multiple cores | First define aggregate handler deadlines and state ownership; then evaluate a separately approved isolated worker model, not thread-per-connection |
| Shared mutable application data across concurrent requests | Design an explicit owner/actor via typed queues; do not rely on worker globals |

## 10. Proposed Phases

These phases are proposed only. They are not scheduled, committed, or authorized by this study. Each phase requires its own approval and must not weaken existing sequential guarantees.

### Phase 0 - Scope and contract approval

- Decide whether bounded multi-connection HTTP/1.1 serving is a product requirement.
- Update requirements and public API classification only after approval; define non-goals unchanged by concurrency (no keep-alive, TLS, HTTP/2, POSIX, or signal shutdown unless separately approved).
- Select the event-loop connection cap and buffer-budget strategy based on measured limits. Do not invent defaults.

Exit criteria: approved requirements, explicit resource bounds, and agreed compatibility behavior for `listen`/`listen_config`.

### Phase 1 - Transport readiness prototype

- Prototype bounded non-blocking/readiness Winsock primitives in the existing C sidecar (`select`/`WSAPoll` choice documented and tested). Keep C limited to socket readiness and byte movement with no heap allocation or retained Goose pointers.
- Add strict C tests for readiness, partial send/read, timeout, close, repeated init/cleanup, and bounded handle sets.
- Add isolated Goose probes for the new `extern fn` declarations and error preservation.

Exit criteria: C and Goose loopback tests pass under the verified toolchain; boundary rules are unchanged; no HTTP policy enters C.

### Phase 2 - Bounded event-loop core

- Add a new server loop with a fixed connection table, listener ownership, per-slot request buffers, incremental parser use, existing compile-time `dispatch_request`/middleware path, checked serialization, and exactly-once slot cleanup.
- Preserve existing sequential `serve_*`/`listen` APIs and tests; add the new loop as a separate additive API path.
- Reject or close at the connection cap with a documented policy and no unbounded queueing.

Exit criteria: multiple loopback clients interleave partial requests successfully; parser limits, `413`, serializer failure zero-write behavior, close-once, and existing single-connection semantics remain passing.

### Phase 3 - Deadlines, backpressure, and slow-peer handling

- Generalize receive deadlines to per-slot state, add non-blocking send progression and bounded per-slot send/drain deadlines, and handle peer disconnect/reset/timeouts without blocking other slots.
- Bound total per-loop memory and document the formula; add tests for table full, queue/readiness saturation, slow readers/writers, and slot reuse.
- Decide explicitly whether handler/middleware runtime deadlines remain out of scope; if they are required, design separately without claiming event-driven I/O solves them.

Exit criteria: stress/interleaving tests show no slot starvation, leak, or double close; worst-case memory stays within declared bounds.

### Phase 4 - Hardening, documentation, and integration

- Add adversarial loopback tests for partial reads/writes, trickling clients, simultaneous disconnects, malformed input, repeated start/stop, and host scheduling variance.
- Update `README.md`, `PRD.md`, `docs/architecture.md`, `docs/tcp-transport.md`, `docs/public-api.md`, and examples only as approved; keep verified/unverified edges separate.
- Remove temporary artifacts and run the complete repository validation matrix.

Exit criteria: full validation passes with no production claim beyond tested Windows Winsock2 loopback and the verified Goose/CLANG64 toolchain.

### Deferred track - Isolated worker experiment

Only after a separate decision and preferably after the event-loop track, prototype a fixed worker pool with an application-supplied concrete worker, bounded queue types/limits, a single owner for mutable state, explicit socket ownership, and shutdown/abort tests. Stop if generic dispatch cannot be exposed cleanly or if measured resource cost outweighs the benefit.

## 11. Risks and Unresolved Questions

### Risks

- **Single-loop head-of-line blocking:** A long handler or middleware blocks every connection on the loop thread. Existing deadlines cover request reception only; aggregate handler/serialization/send deadlines are not guaranteed.
- **Cleanup regressions:** Splitting a blocking connection path into a slot state machine can leak handles, double-close, or let drain/send phase delay other clients. Existing exactly-once close and bounded-drain invariants need dedicated concurrency tests.
- **Transport boundary creep:** Readiness and partial-send state are legitimate socket operations, but adding HTTP policy, dynamic allocation, retained Goose pointers, or IOCP/thread machinery to C would violate the architecture.
- **Generic dispatch gap for threads:** Feather's application API is generic over handler/middleware enum types and compile-time dispatchers. A non-generic `thread_fn` cannot be a framework worker for all applications; workaround shims push concurrency boilerplate into applications.
- **Silent app-state changes:** Moving handlers into workers changes globals into per-worker snapshots. Existing apps could lose updates or observe stale state. Queue-based actors add copies, message-type proliferation, and ordering/fairness questions.
- **Queue footguns:** Unbounded queues until `qlimit`, count-limited rather than byte-limited queues, global per-type queues, and discarded `qput` booleans can hide overload. A worker blocked in `qget` also has no timeout unless the timed variant is used.
- **Worker abort and shutdown:** Contained workers do not guarantee FFI socket cleanup; main returning kills running workers; there is no cancel and no non-blocking wait. Shutdown must be a tested protocol before `tcp_cleanup`.
- **Resource limits:** Per-worker 2 GB stack reservations and 8 MB native stacks are large; `hardware_threads()` is capped by stack planning, not a memory benchmark; `GS_STACK_BUDGET` is not enforced. Address space can be exhausted even when resident memory looks modest.
- **Unverified socket concurrency:** The probes did not use Winsock handles from multiple Goose workers or transfer/close them across workers. Any threaded design must prove this on the verified platform before relying on it.
- **Platform/toolchain scope:** Results apply only to Goose v2026.6, CLANG64, and Windows Winsock2 loopback. No behavior is claimed for other Goose versions, compilers, or operating systems. Measurements are single-host snapshots with no benchmark methodology.

### Unresolved questions

1. Is bounded multi-connection serving an approved product requirement, or should Feather remain sequential? If approved, what concurrent-connection budget and resource ceiling are acceptable?
2. Is a synchronous slow handler acceptable in the event loop, or must handler/middleware runtime and total response time be bounded? Those are currently outside the request deadline and would be separate scope decisions.
3. What new configuration fields and defaults are needed for `max_connections`, readiness wait, connection-full behavior, and total memory budget? No values are fixed in this study.
4. What should happen when the connection table is full: stop accepting until a slot frees, close the accepted socket immediately, or send a bounded response such as `503` before closing? The policy must preserve cleanup and backpressure.
5. Which transport readiness approach is appropriate on the supported Winsock2 target: bounded `select`, `WSAPoll`, or another mechanism? What handle limit and fairness guarantee result?
6. If a worker pool is ever pursued, what application-facing API supplies a concrete non-generic worker while keeping Feather's router/middleware dispatch usable? How is mutable application state owned and accessed?
7. How would socket ownership be guaranteed if a worker aborts after an FFI call? Is a main-owned-I/O design required, or can worker-owned close be made a documented restriction with tests?
8. What shutdown behavior is required? There is no signal-driven graceful shutdown or accept timeout in the current baseline; adding either is a separate scope-expanding decision.
9. Which queue designs are acceptable for bounded messages with variable-size payloads, and how are byte limits enforced when `qlimit` counts messages only?
10. What evidence is required before any concurrency claim: which loopback adversarial tests, strict C checks, timing bounds, memory-limit checks, and documentation updates?

## 12. Milestone 9 Phase 9 feasibility findings

An isolated prototype was built in `experiments/event_loop/` without modifying `src/`, public APIs, `PRD.md`, existing examples, or existing tests. It uses a bounded single-thread Goose event loop, a fixed slot table, and a small non-blocking Winsock2 C sidecar (`select`, `FD_SETSIZE` 256, no allocation, no retained pointers, no mutable globals). Goose retains HTTP parsing, handler dispatch, `parse_request`, `serialize_response_checked`, deadlines, status mapping, and cleanup decisions.

Verified on the same toolchain and host as sections 1-11: Goose v2026.6 (runtime `7dae532b125a`), clang 23.1.8 (MSYS2 CLANG64), Windows 11 Home build 26300, Winsock2 loopback only. All claims below are limited to that environment.

Answers to the unresolved questions in section 11:

1. **Product requirement and budget:** Not decided and not changed by this prototype. The experiment used an explicit capacity cap of `1..64` slots (`EVENT_MAX_CONNECTIONS`), validated before serving. With 16,384-byte request and response buffers per slot, worst-case embedded slot storage is about 2 MB for 64 slots. This is a prototype bound, not an approved default.
2. **Synchronous slow handlers:** Confirmed as the main architectural cost. A 300 ms `/slow` handler blocked a concurrent `/fast` request for about 278 ms (total slow request about 302 ms). Event-driven I/O interleaves slow/partial peers, not blocking handlers. Handler runtime deadlines remain a separate scope decision; the prototype does not claim to bound them.
3. **Configuration:** Prototype fields are `capacity`, `max_request_len`, `max_response_len`, `request_timeout_ms`, `response_timeout_ms`, and `poll_interval_ms`. The defaults are inherited request/response limits (16,384 bytes), the existing server request timeout, and a 25 ms poll interval. No production defaults are proposed here.
4. **Connection-full policy:** The prototype always drains accepts in batches of up to 16 and immediately accepts and closes excess sockets, counting `rejected_connections` and `closed_connections`. Closing with unread client bytes can produce a Windows reset (`WSAECONNRESET`) rather than a clean EOF; a `503` or stop-accepting policy is not implemented. Any production policy needs explicit approval and tests.
5. **Readiness mechanism:** Bounded `select` was sufficient and verified for one listener plus up to 64 connections (65 handles, under the 256-handle set limit). `WSAPoll` and IOCP remain unverified and would require separate probes or an architectural decision. `select` cost is O(handles); fairness beyond the tested scenarios was not measured.
6. **Worker-pool API:** Not exercised. The event loop preserves compile-time generic handler dispatch by calling `run_event_loop<HandlerF>(..., HandlerF)`. No decision was made for a worker pool or concrete non-generic worker API.
7. **Socket ownership under worker abort:** Not applicable to this single-thread loop; the loop owns every listener/slot handle and closes each at most once. Worker/FFI abort ownership remains unresolved for any future threaded design.
8. **Shutdown behavior:** No signal-driven graceful shutdown or accept timeout was added. Tests stop through `max_requests` and `max_runtime` control limits. Shutdown closes every active slot, then the listener, counts close errors, and preserves the primary loop error; `event_cleanup` runs after the loop returns.
9. **Queue designs:** Not addressed; no queues or workers were introduced.
10. **Required evidence:** The prototype produced strict C transport tests (`-std=c11 -O2 -Wall -Wextra -Werror`), Goose assert tests, a 14-scenario integration script, benchmark measurements against the existing synchronous server, and full repository validation. The remaining evidence gaps are listed below.

Concrete prototype evidence:

- `tests/tcp_event_c_test.c` covers repeated init/cleanup, invalid arguments/handles/timeouts, poll timeout, multi-accept, partial receive and `WSAEWOULDBLOCK`, EOF, forced partial send/resume with a 512 KB payload and `WRITABLE`, close, and repeated listen/close.
- `tests/event_loop_test.goose` covers configuration validation, fast request, malformed `400`, handler failure `500`, serializer failure with zero output, oversized `413`, idle request deadline, capacity overflow accounting, and response-deadline sweep.
- `tests/event_loop_integration.ps1` covers 14 scenario groups: 8 concurrent fast clients; partial request interleaved with fast request; malformed `400`; handler `500`; 8 KB response to a slow reader; 20 sequential cycles; slow handler blocking a fast request; idle timeout; trickle bytes closed at the absolute request deadline; disconnect during partial request; disconnect while handler is pending (send error); disconnect after partial response; capacity overflow with accept-and-close accounting; and serializer/request-limit failures. Every run asserted `accepted_connections == closed_connections`, with no poll/accept/close errors.
- Benchmark (`tests/event_loop_benchmark.ps1`, 32-client `multi`, event server capacity 64 and 5 ms poll): all 32 requests completed in all three trials. Event loop trials took `1.234`, `1.417`, and `1.793` ms (25,940 / 22,580 / 17,851 rps). Synchronous `tests/reliability_server` `/ok` trials took `1.548`, `1.344`, and `1.783` ms (20,672 / 23,801 / 17,951 rps). Tiny handlers on loopback do not show a large throughput separation.
- Where one client holds the synchronous path: a fast request during a held partial request took `17.162` ms on the event loop versus `482.209` ms on the synchronous baseline (500 ms request timeout). A fast request during a 300 ms synchronous handler took `278.399` ms, confirming head-of-line blocking. Two hundred sequential connect/request/close cycles took `2,786.268` ms on the event loop and `2,555.062` ms on the synchronous baseline, dominated by loopback connect/close latency.

Observed limitations that must stay explicit:

- App-level partial response writes and response-deadline expiry were not triggered end-to-end over loopback with the 16,384-byte response cap: Windows loopback accepted the full response in the first non-blocking send in probes. Forced partial send/resume is covered in the C transport test, and deadline sweep logic is covered by a Goose slot test; a real slow-reader network test or a deterministic loop injection point is still needed.
- No post-error bounded drain: closing a socket with unread input can cause a Windows reset and can lose a pending error response. The oversized-request integration sends exactly the configured limit and does not claim reliable `413` delivery after arbitrarily large unread input.
- Single request per connection; no keep-alive, pipelining, TLS, HTTP/2, IPv6, DNS, POSIX, or non-Windows support.
- No handler/middleware runtime deadline, no graceful signal shutdown, no accept timeout, and no measured soak/fairness/memory high-water test beyond the bounded slot accounting.
- All measurements are single-host loopback snapshots, not performance or capacity guarantees.

### Phase 9 recommendation

**Modify and continue only as an isolated feasibility experiment; do not integrate into production yet.**

The prototype answers the core feasibility question: Feather can serve multiple simultaneous connections with a bounded single-thread loop while reusing its parser, serializer, HTTP types, and compile-time generic handler dispatch, with deterministic exactly-once cleanup and explicit memory bounds. It also confirms the central limitation: blocking handlers still block every connection, and connection-full and slow-reader edge behavior need explicit product policy.

Before any production integration, modify the experiment to resolve these gates: approve the product requirement and connection/resource defaults; choose the connection-full policy (currently immediate close) and decide bounded error-response delivery/drain behavior; define whether handler runtime deadlines are required; exercise a genuine slow-reader partial response path and response deadline end-to-end; test `WSAPoll` if capacity or fairness needs it; and add stress/soak, fairness, and memory high-water measurements. Only after those gates should an additive API path and production documentation be proposed; the sequential server remains unchanged and supported.

## 13. Milestone 10 reliability and stress findings

Milestone 10 continued the isolated experiment in `experiments/event_loop/` without production API or `src/` changes, no threads/async runtime, and no keep-alive/pipelining/TLS/HTTP2/POSIX scope expansion. The single-thread bounded architecture, fixed `ConnectionSlot[64]`, inline request/response buffers, existing parser/serializer/types, no-allocation C transport boundary, and exactly-once cleanup were preserved. One experimental transport change was made: each `write_connection_response` send slice is capped at 1024 bytes so partial sends can be observed on Windows loopback. A test-only accepted-socket `SO_SNDBUF` override (`test_send_buffer_bytes`, default `0`) was added to the experiment; it is not a production API. Experimental transport/listener support for a numeric IPv4 bind address and a client test-only target-address environment variable were also added for local non-loopback testing.

Environment: Windows 11 Home (10.0.26300 build 26300), 12th Gen Intel Core i5-12450HX, 12 logical processors, Wi-Fi interface `192.168.0.188/24` gateway `192.168.0.1`, Goose v2026.6 (runtime `7dae532b125a`), clang 23.1.8 (MSYS2 CLANG64), Winsock2. All results are single-host snapshots; no performance guarantee is claimed.

### 13.1 Test methodology and reproducible commands

Scripts (PowerShell, repository root, compiler `$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'`):

- Strict C: compile `experiments/event_loop/tests/tcp_event_c_test.c` directly with `-std=c11 -O2 -Wall -Wextra -Werror -lws2_32`; run `tcp_event_c_test.exe`. `tests/event_loop_transport_probe.ps1` compiles/runs the `select` versus `WSAPoll` probe under the same flags.
- Goose: `event_loop_test.goose` covers config validation (including the test send-buffer range), request/response errors, deadlines, overflow, and response-deadline sweep.
- `tests/event_loop_backpressure.ps1`: actual slow-reader client, server `SO_SNDBUF=512`, client `SO_RCVBUF=512`, 1024-byte send slices, multi-chunk `/big` response, response-deadline progress, slot recovery, and partial-response disconnect.
- `tests/event_loop_fairness.ps1`: one slow reader with repeated 16-client fast bursts, four simultaneous partially transmitted responses with 12 fast clients, 100 churn cycles during a slow reader, three 32-client simultaneous-readiness trials, and capacity pressure with four partial slow readers plus overflow and recovery.
- `tests/event_loop_soak.ps1`: bounded mixed workload with memory sampling before/after, 200 fast connection cycles, malformed batch, handler-failure cycles, 16 slow readers at capacity saturation plus overflow/recovery, idle timeout holds, and summary accounting.
- `tests/event_loop_nonloopback.ps1`: same-host local Wi-Fi IPv4 bind/connect smoke for slow reader, concurrent clients, partial disconnect, and capacity pressure.
- Existing regression commands: all Goose test suites, examples, event-loop integration, router/REST/reliability scripts, and `git diff --check`.

### 13.2 Backpressure evidence

The previous inability to trigger app-level `WSAEWOULDBLOCK` was resolved on the real socket path:

1. **Healthy slow reader:** Server accepted socket `SO_SNDBUF=512`, client `SO_RCVBUF=512`, 8086-byte `/big` response (`Content-Length: 8000`), client reads 16 chunks of 512 B every 15 ms. Result: `accepted=2 closed=2 completed=2 partial_response_sends=7 send_blocked_events=4`; client `status=200 response_len=8086 complete=1 body_all_b=1`. All error counters zero.
2. **Response deadline with progress:** 250 ms response deadline, capacity 1, slow reader reading 256 B every 80 ms. Server summary `accepted=2 closed=2 completed=1 response_deadline_closes=1 partial_response_sends=4 send_blocked_events=2 send_errors=0`; the slow client received only 4096/8086 bytes; after 600 ms a fast request succeeded on the freed slot in `1.119 ms`. This proves deadline is absolute and not extended by send/read progress.
3. **Disconnect during partial response:** Client read 64 bytes and held 100 ms before `SO_LINGER` reset. Server summary `accepted=1 closed=1 completed=0 partial_response_sends=3 send_blocked_events=1 send_errors=1`; no close/accept/poll errors. Exactly-once close held.
4. **Unsent-byte tracking:** The healthy slow reader validates all 8000 body bytes and the full 8086-byte length after multiple `WSAEWOULDBLOCK`/resume cycles; the C test retains the 512 KB forced partial-send/resume check.

### 13.3 Fairness measurements

`event_loop_fairness.ps1` passed all assertions:

- One partial slow reader held while 3 trials of 16 fast clients ran: 16/16 each trial; medians 0.541 / 0.497 / 0.518 ms, p95 0.872 / 0.740 / 0.863 ms, max 0.872 / 0.740 / 0.863 ms, throughput 17,571 / 21,044 / 17,600 rps. Slow reader completed all 8086 B. Summary `completed=49 accepted=49 closed=49 partial=7 blocked=5`.
- Four simultaneous partial responses plus 12 fast clients: 12/12, median 0.543 ms, p95 0.795 ms, max 0.795 ms, 13,960 rps; all four slow readers completed 8086 B; summary `completed=16 partial=28 blocked=20`.
- 100 sequential connection cycles during one partial slow reader: 100/100 in 1,355.680 ms; slow reader completed; summary `completed=101 accepted=101 closed=101`.
- Three simultaneous-readiness trials with 32 clients: 32/32 each; max 1.467 / 1.093 / 1.453 ms; 21,107 / 28,617 / 21,472 rps; summary `completed=96`.
- Capacity pressure at capacity 4 with 4 partial slow readers: overflow client rejected with `response_len=0` in 19.561 ms; all four slow readers completed; recovery `/fast` returned 200; summary `accepted=6 rejected=1 closed=6 completed=5 partial=28 blocked=20`.

No starvation/fairness defect requiring a scheduling change was found at the tested 65-handle bound. Fast-client maxima stayed below 1.5 ms in all loopback fairness runs.

### 13.4 Soak and memory measurements

`event_loop_soak.ps1` mixed 5 × 40 fast cycles, 40 malformed requests, 30 handler failures, 16 concurrent healthy slow readers at saturation plus 4 overflow rejections and 16 recovery clients, 4 partial-request timeout closings with 8 concurrent fast clients, and a final request. Server summary: `accepted_connections=319 rejected_connections=4 closed_connections=319 completed_requests=311 parse_error_responses=40 handler_failures=30 request_deadline_closes=4 partial_response_sends=112 send_blocked_events=80`; serialization/response-deadline/receive/send/peer/accept/poll/close errors all `0`. Active connections at end = `accepted - closed = 0`.

Process memory samples (PowerShell `Process`, MB): initial working set `8.457`, private `10.789`, peak WS `8.457`; after wave 1 `8.500-8.512` / `10.801-10.812`; waves 2-5, malformed, failures, and saturation stable at `8.512` / `10.812`; after workload `8.523` / `10.824`, peak `8.523`; after 300 ms idle unchanged `8.523` / `10.824`. Deltas: working set `+0.066 MB`, private `+0.035 MB`, idle private `0.000 MB`. This shows warm-up then stabilization in one bounded run; it does not prove long-duration absence of leaks. Kernel socket-buffer memory is not process working set, and working set alone is not treated as leak evidence.

### 13.5 Real-network status

No second machine was available. The host has a non-loopback Wi-Fi IPv4 interface (`192.168.0.188/24`, gateway `192.168.0.1`). `event_loop_nonloopback.ps1` bound the server to `192.168.0.188` and connected clients to that local address (slow reader + fast concurrency, 8 concurrent clients, partial disconnect, capacity pressure with 8 slow readers + overflow, recovery). It passed: `accepted=24 rejected=1 closed=24 completed=22 partial=66 blocked=46 send_errors=1`. This is same-host local-address validation, not two-machine/LAN validation; firewall, second-host, packet-loss, reordering, and internet behavior remain untested and are not claimed.

### 13.6 Transport comparison evidence

`transport_backend_probe.c` (strict flags) compared 65-handle zero-timeout polling over 5,000 iterations on loopback. Three runs: `select` average `8.768`, `10.513`, `7.849` µs; `WSAPoll` average `19.973`, `22.385`, `16.680` µs; both reported the single readable socket. A later validation run measured `13.864` versus `14.583` µs, still with `select` lower under host scheduling variance. At current capacity `select` is simpler, has lower measured polling cost, and keeps flat caller-owned FFI buffers with no retained pointers or C allocation. `WSAPoll` removal of the `fd_set` cap is not needed at 65 handles and its Windows error/reporting corners need dedicated tests. IOCP requires overlapped operations, persistent C-side buffers, completions, and lifetime/close-race machinery, crossing the current C boundary; it is not justified by current evidence. Recommendation: keep `select` for this experiment; revisit `WSAPoll` only if capacity grows and measured polling cost/fairness warrants it; do not introduce IOCP without a separate architecture decision.

### 13.7 Newly discovered issues, remaining risks, and recommendation

- No server accounting, close-once, or starvation defect was found under the Milestone 10 tests.
- The experimental send path previously attempted the whole remaining response per `send`; loopback buffered small responses, masking backpressure. Bounded 1024-byte send slices plus the test-only `SO_SNDBUF` override now exercise the real partial-send path without production changes.
- A server response deadline can close the slot while the client still has buffered bytes to drain; client-observed EOF/time includes drain time. Tests assert server summary, slot recovery, and partial length rather than relying only on client close time.
- Remaining risks: no two-machine/real-network fault test; no signal shutdown/accept timeout; connection-full policy still accept-and-close (no `503`); no handler/middleware runtime deadline; 16 KB response cap required test-only tiny socket buffers to force backpressure; no long-duration soak; kernel socket-buffer memory and heavy-load/multi-core fairness unmeasured.
- **Recommendation: continue only as an isolated feasibility experiment; do not integrate into production.** Milestone 11 should pursue two-machine/LAN validation if an environment is available, decide production connection-full and handler-deadline policy separately, and keep production API/architecture changes behind explicit approval. If no new requirement is approved, retain this as feasibility evidence only.

## 14. Milestone 11 production readiness assessment

Milestone 11 evaluated unresolved reliability, execution-model, and operational-policy questions without changing production `src/`, `PRD.md`, or public APIs. All additions remain in `experiments/event_loop/` and documentation. The verified environment remains Windows 11 Home build 26300, i5-12450HX, Goose v2026.6 (runtime `7dae532b125a`), clang 23.1.8 (CLANG64), Winsock2; no second machine was available.

### 14.1 Long-duration soak extension

`event_loop_long_soak.ps1` ran six repeated mixed waves for a recorded `27.048 s` with `capacity=4`, `request_timeout=300 ms`, `response_timeout=1000 ms`, `poll_interval=5 ms`, and test-only `SO_SNDBUF=512`. Each wave combined 50 fast connection cycles, 10 malformed requests, 10 handler-failure cycles, one healthy slow reader, one partial-response disconnect, two partial-request timeout holds plus two fast clients, four slow readers at full capacity plus one overflow rejection, one response-deadline partial response, and one recovery request.

Summary:

```text
ok=true error=0 accepted_connections=499 rejected_connections=6 closed_connections=499
completed_requests=469 parse_error_responses=60 handler_failures=60
request_deadline_closes=12 response_deadline_closes=6
receive_errors=0 send_errors=6 partial_response_sends=264 send_blocked_events=180
peer_disconnects=0 accept_errors=0 poll_errors=0 close_errors=0 ticks=3574
```

Active connections at end = `499 - 499 = 0`. Process memory: working set `8.461 MB` initial to `8.516 MB` after workload (`+0.055 MB`), private commit `10.789 MB` to `10.812 MB` (`+0.023 MB`), peak working set `8.516 MB`, 300 ms idle private delta `0.000 MB`. Memory stabilized after warm-up, but this bounded run does not establish leak-free behavior over hours/days; kernel socket buffers are outside process working set.

### 14.2 Network validation status

No second machine was available or controlled, so no LAN/two-machine test was executed. The host has one Wi-Fi IPv4 interface (`192.168.0.188/24`, gateway `192.168.0.1`). The Milestone 10 same-host non-loopback local-address experiment is not LAN validation and is not counted as such. Real two-machine topology, firewall behavior, packet loss/reordering, and LAN concurrency remain unvalidated.

### 14.3 Synchronous handler execution analysis

`event_loop_handler_blocking.ps1` measured:

- One `slow_ms=400` handler blocked a fast request to `340.539 ms` (slow request total `425.482 ms`); all 2 connections completed.
- Two simultaneous `slow_ms=300` handlers blocked a fast request to `584.025 ms`; slow max was `606.511 ms`; all 3 connections completed.
- With request timeout `250 ms` and a `600 ms` handler, a partial request's deadline close occurred at `647.139 ms`, delayed until the handler returned (`request_deadline_closes=1`), then recovery succeeded.
- With response timeout `250 ms` and a `600 ms` handler, a partial slow reader closed after `681.104 ms` with `3072` bytes (`response_deadline_closes=1`), then recovery succeeded.

Cause: handler dispatch runs synchronously inside the event-loop thread; `sweep_event_deadlines`, polling, accept, send, and cleanup state transitions cannot occur during handler execution. Deadlines are enforced only between synchronous steps, so handler duration is outside request/response deadline guarantees.

While revalidating the Milestone 9 integration script, its timeout/disconnect scenario was found to be timing-dependent after a peer reset: a send to a reset socket may error or complete before the reset is observed, changing `completed_requests` between 3 and 5 across runs. The experimental script now shuts that server down via bounded `max_runtime`, still asserts `accepted=closed=8`, requires send-error evidence, and accepts `completed_requests` in `3..5`; no server accounting defect was found.

Approach evaluation:

- **Cooperative non-blocking handlers:** would preserve loop progress but needs async/await or task/continuation semantics absent in Goose v2026.6; coroutine frames cannot safely hold growable request/response state across yields. Requires language/runtime and handler API change.
- **Explicit handler execution budgets:** useful as observability/contract, but cannot preempt a synchronous Goose function; a check after return is too late to prevent loop blocking. Cooperative in-handler checkpoints require application discipline and handler rewrites.
- **Isolated worker execution:** the only design that bounds loop blocking while keeping the event loop as socket owner. Requires an application-supplied concrete `thread_fn` worker (workers cannot be generic), bounded copied messages/queues, single-owner mutable state, and shutdown/FFI cleanup protocol; separate architecture approval required.

Smallest viable future design: keep the event loop as sole socket/state owner, define strict short-handler execution budget contracts for the baseline, and add a separately approved fixed handler-worker tier only for handlers that cannot satisfy that budget. Do not add threads, worker pools, async/await, or coroutines in this milestone.

### 14.4 Connection overload policy

`event_loop_overload.ps1` filled the only slot with a partial slow reader and tested overflow clients. An idle overflow connection closed in `0.845 ms` with EOF (`raw_error=0`, zero response bytes); a partial-request overflow closed in `1.382 ms` with `WSAECONNRESET` (`raw_error=10054`, zero response bytes; a rerun observed `10053` `WSAECONNABORTED`). Summary: `accepted=3 rejected=2 closed=3 completed=1`, all error counters `0`; the occupied connection completed normally.

Policy comparison:

- Immediate close: bounded O(1) resource use, no extra handles/buffers, no slow-client queue occupancy, explicit `rejected_connections`; no HTTP status and unread client bytes can reset.
- Bounded pending admission: adds queue handles/state and timeout/slow-client risks; complicates exactly-once accounting; not recommended as default.
- HTTP 503: reliable delivery needs request reading or bounded drain to avoid Windows reset; slow clients can consume rejection capacity; not safe to promise under current boundary without a separate drain/response policy.
- Explicit metrics: retain `accepted_connections`, `rejected_connections`, and `closed_connections`; optional rate-limited reason logging can be added later.

Recommendation: retain immediate accept-and-close with explicit rejection metrics and documented EOF/reset behavior. Consider bounded admission or `503` only after a product decision defines client retry semantics and a bounded drain/response budget.

### 14.5 Shutdown behavior

`event_loop_shutdown.ps1` held an idle connection, a partial request, and two partial slow-reader responses on full `capacity=4` with request/response timeouts `5000 ms`, then shut down via `max_runtime=2000 ms`. Result: server shutdown elapsed `2016.380 ms`; `accepted=4 closed=4 completed=0 rejected=0`, deadline/error counters all `0`, `partial_response_sends=12`, `send_blocked_events=8`, active connections `0`. Idle and partial-request clients closed at `1959.371 ms` and `1915.655 ms`; slow readers had `6144` partial bytes each and drained buffers client-side after close.

Every accepted socket had one event-loop owner, closed through the single guarded path, and no slot state remained. Shutdown did not wait for client-side drain and was bounded by the loop control. Signal-driven shutdown remains absent. Required future integration: a native Windows control event set by a host/console handler (never calling Goose from the handler) must be observed on a bounded poll tick or wake a waitable event; the loop must stop accepting, apply an explicit close-or-bounded-drain policy to active slots, close every slot and listener exactly once, then call `event_cleanup`. That needs a separate transport/API design.

### 14.6 Final production adoption decision

**Decision: 3 — Remain experimental. Do not integrate into production.**

Evidence supports bounded I/O concurrency, backpressure, fairness, cleanup accounting, and short bounded soak stability in the isolated prototype. Production readiness is blocked by unresolved architecture and policy requirements: synchronous handlers block all connections and cannot be preempted; no signal-driven graceful shutdown; overload closes without safe HTTP status delivery; no two-machine/LAN validation; only a ~27-second soak; test-only socket tuning required to exercise 16 KB partial-response backpressure; and no approved production defaults/contracts for capacity, handler execution, state ownership, or deadlines.

Required changes before reconsidering production adoption (each separate architectural/product work): choose handler execution model (short-handler budget contract plus isolated worker tier if blocking work is needed); design signal/control shutdown and active-connection policy; decide overload/drain behavior; define production configuration/resource defaults and public API classification; run two-machine/LAN and longer soak/stress validation; preserve sequential server compatibility until an additive production path is approved.
