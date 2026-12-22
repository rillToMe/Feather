# Feather Handler Execution Architecture Study

Status: research and architecture study only. This document does not implement handler concurrency, a worker pool, coroutines, an async runtime, or production integration of the experimental event loop. It does not add public API or change `PRD.md` commitments. The sequential server remains Feather's only supported server.

Verified toolchain and platform for this study:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
Windows 11 (build 26300), Winsock2, loopback only
```

The study is limited to Goose v2026.6 compiler behavior, the installed Goose documentation, Feather's current source, and isolated probes compiled in a temporary directory outside the repository. Probe artifacts were removed before finishing. No production `src/`, tests, examples, or `PRD.md` changes were made.

## 1. Executive Summary

Feather's experimental event loop can serve multiple connections and enforce I/O deadlines, but a synchronous Goose handler blocks the single event-loop thread. Milestone 11 measured one 400 ms handler delaying a fast request by about 381 ms and two 300 ms handlers delaying a fast request by about 591 ms. Request and response deadlines cannot preempt Go code; they are only observed between synchronous steps.

Goose v2026.6 provides two usable execution mechanisms:

- **Native C FFI** (`extern fn` / `extern "lib"`) for scalar, flat fixed-size values, references, slices, and builders. C can create and join native Windows threads and use Win32 mutexes/atomics on C-owned data. Native C threads cannot call Goose code or exported Goose functions.
- **Goose workers** (`thread_fn`, `thread_spawn`, `thread_wait`, typed queues). Workers execute Goose code, but have copied globals/arguments, no shared mutable memory, no locks/atomics, no generic worker entry, high stack/memory cost, and no cancellation or non-blocking completion wait.

The language has no locks, atomics, memory orderings, channels, futures, async/await, task scheduler, or shared mutable state. Coroutines exist experimentally but are stackless fixed-size frames without a scheduler and cannot hold growable request/response buffers across a yield; they are not a handler runtime.

Recommended target for an event loop that must tolerate slow or blocking application handlers: **Model B, a fixed handler-worker tier made from Goose `thread_fn` workers, with the event loop retaining sole socket and connection-state ownership**. The application supplies a concrete worker entry because `thread_fn` cannot be generic; jobs and results cross through bounded flat queues; the event loop parses requests, dispatches copies to workers, serializes returned responses, owns deadlines and socket cleanup, and discards late results by job generation token. Native C worker threads are not a handler-execution mechanism because they cannot call Goose handlers.

Model A (synchronous handlers with a strict short-handler contract) remains the only zero-API-change option, but it cannot prevent a slow handler from blocking the loop. Model C (cooperative non-blocking handlers) is not practical without Goose language/runtime changes. No production implementation is recommended from this study; the event loop remains experimental.

## 2. Verified Goose Capabilities

### 2.1 Execution and FFI capabilities

| Capability | Verified status |
| --- | --- |
| `extern fn` calls to C symbols | Supported for scalars, `bool`, flat fixed-size structs/arrays/enums, `T&` pointers, `T[:]` borrowed slices, and `T[>..]&` builders. Results are one scalar/flat fixed value or nothing. |
| Calling native Windows functions | Direct `extern fn` symbols and `extern "kernel32" { ... }` shared-library block members compiled and ran (`GetCurrentThreadId`, `GetTickCount64`, `GetCurrentProcessId`, `SleepEx`). |
| C sidecar (`foo.build` + `c_sources`) | Supported for program/package-local native code; compiled with the selected CLANG64 clang and linked with the Goose build. |
| Native Windows thread creation/join | Supported from C sidecar C (`CreateThread`, `WaitForSingleObject`, `CloseHandle`, `GetExitCodeThread`). Four native C threads worked and joined in a Goose `extern fn` call. |
| Mutexes/synchronization | Not in Goose language/stdlib. Win32 `CRITICAL_SECTION` in C works on C-owned state; `InterlockedIncrement` works for C atomics. |
| Atomics | Not in Goose language/stdlib. C `InterlockedIncrement` worked in the probe. |
| Shared mutable memory | Not offered between Goose workers: spawn arguments and globals are copied. C native threads can share C-owned memory and a borrowed Goose buffer only while the Goose call is active and C joins before returning. |
| Callback interoperability | C function-pointer parameters are rejected in Goose `extern fn`. C called from Goose cannot call an exported Goose function before returning (aborts). Native C worker threads cannot call Goose exports. |
| Error propagation from native threads | No exception/callback channel. C workers store an error/result in C-owned context; after join, the C entry point returns it through `bool`/out parameters. |
| Safe Goose-to-C data transfer | Borrowed slice/ref is valid only during the call. C may write through mutable slice/`T&` and append through builder. C may return an opaque `u64` pointer; `ffi::bytes`/`ffi::cstr` copy C-owned memory into Goose-owned storage. |
| Goose worker concurrency | `thread_spawn`/`thread_spawn_contained`/`thread_wait`, typed queues, `qlimit`, and copied flat values work with `goose build`. `goose run` rejects thread programs. |
| Coroutines | Experimental `coro fn` compiles and resumes with caller-driven `resume`; frames are fixed-size/flat with restrictions. No scheduler or hidden allocation. |

### 2.2 Unsupported or unavailable capabilities

| Capability | Verified result |
| --- | --- |
| Goose mutex/rwlock/condition variable | Compiler diagnostics `unknown function: mutex`, `unknown function: rwlock`, `unknown function: condvar`. |
| Goose atomics | `unknown function: atomic_new`. |
| Goose channels/futures/tasks | `unknown function: channel`, `unknown function: future_new`, `unknown function: task_spawn`. |
| Goose async/await | `async` is rejected as a top-level declaration (`top-level declaration expected, found 'async'`); `await` is not an expression keyword (`expected ';' ... found 'work'`). |
| Thread-local declarations | `top-level declaration expected, found 'thread_local'`. |
| Generic worker entry | `thread_fn generic_worker cannot be generic`. |
| Storing function values/callbacks | `function value types are compile-time only and cannot be stored`; `extern fn` callback parameter rejected. |
| Passing non-fixed values across FFI | `parameter value of type BadValue cannot cross to C: only fixed-size values cross by value`. |
| Shared mutable Goose globals across workers | No shared memory. A flat growable global (`u8[>..]`) was copied to the worker (worker saw initial content and changed only its copy); a non-flat mutable slice global reached by a worker is rejected: `thread programs may access only flat globals, and let globals whose references lead only to static data`. |
| C callbacks into Goose exports | Calling an export from Goose-called C aborts with `goose runtime error: export fn add was called by C that Goose code called, before it returned; only a C host may call an export, between its calls into Goose`. This occurred for C called on the same native thread and for a C native Thread spawned inside that call. |
| C native thread running Goose handlers | Unsupported: native threads cannot call Goose exports/handlers; exports are initial-thread and host-call-bound. |
| Coroutine holding growable state across yield | Rejected: `coro fn scratch yields while non-fixed-size local buffer ... is in scope`. |
| Nested-function yield | Rejected: `yield outside the body of a coro fn: fn nested cannot suspend the coroutine it is declared in`. |

## 3. Compiler Probe Results

All probes were isolated files under a temporary directory and compiled with `goose check` / `goose build --cc E:\Tools\msys2\clang64\bin\clang.exe`. Supported probes were built and run; unsupported probes were checked and their diagnostics captured. Temporary sources and executables were removed.

### 3.1 Supported probes

| Probe | What it exercised | Observed result |
| --- | --- | --- |
| `native_support.goose` + `native_support.c` | C `CreateThread`/join, `CRITICAL_SECTION`, `InterlockedIncrement`, thread exit codes, borrowed `u8[:]` written by a C thread during the call, error/result propagation from a failed C thread, `const` static pointer + `ffi::bytes` copy | `native_threads started=4 joined=4 atomic=80000 locked=80000 exit_sum=46 tid_ok=4`; `borrowed_fill bytes=64 first=7 last=196`; `native_thread_failure error=42 value=99`; `ffi_bytes_copy len=10 first=0 last=9`. Strict build/run passed. |
| `windows_call.goose` | Direct `extern fn` to kernel32 symbols and `extern "kernel32"` block | `windows_call thread=25060 process=2552 elapsed_ms=16`. |
| `worker_copy.goose` | Goose worker global/argument isolation | Built; worker `shared=15`, main `shared=10`. `goose run` failed with JIT thread diagnostic; `goose build` + run passed. |
| `worker_error.goose` | Contained worker abort and `thread_wait(id, msg)` | `contained_ok=false message=worker failed on purpose (worker_error.goose:2)`. |
| `worker_flat_struct.goose` | Bounded queue full, flat resizable job/result struct copy, worker mutation isolation | `worker_flat_struct result_len=4 original_len=3`; `qput` returned `false` on full queue. |
| `shared_global_behavior.goose` | Flat growable global copy to worker | Worker saw `len=3 first=9 second=1`; main remained `len=1 first=9`. |
| `coro_basic.goose` | Caller-driven coroutine yields/resumes, enum wait/event, nested coroutine calls | `wait_readable`, `wait_timer ticks=2`, `wait_readable`, `yielded=3 result=1`. |
| `export_same.exe`, `export_thread.exe` | C called by Goose attempts to call `export fn add`, directly and from a C native thread | Both compiled; both exited 1 with exact export-before-return runtime error quoted in section 2.2. |

### 3.2 Rejected probes and exact representative diagnostics

| Probe construct | Diagnostic |
| --- | --- |
| `mutex()` | `unknown function: mutex` |
| `rwlock()` | `unknown function: rwlock` |
| `condvar()` | `unknown function: condvar` |
| `atomic_new(1)` | `unknown function: atomic_new` |
| `channel<i64>()` | `unknown function: channel` |
| `future_new<i64>()` | `unknown function: future_new` |
| `task_spawn()` | `unknown function: task_spawn` |
| `async fn work() ...` | `top-level declaration expected, found 'async'` |
| `let x = await work();` | `expected ';' in variable declaration, found 'work'` |
| `thread_local var x ...` | `top-level declaration expected, found 'thread_local'` |
| `thread_fn generic_worker<T>(...)` | `thread_fn generic_worker cannot be generic` |
| `extern fn register_callback(cb: fn(i32) -> i32)` | `function value types are compile-time only and cannot be stored` |
| Non-fixed struct parameter to `extern fn` | `extern fn take_bad: parameter value of type BadValue cannot cross to C: only fixed-size values cross by value` |
| Non-flat slice global reached by worker | `thread programs may access only flat globals, and let globals whose references lead only to static data` |
| Growable buffer in scope across coroutine yield | `coro fn scratch yields while non-fixed-size local buffer ... is in scope` |
| `yield` inside nested function | `yield outside the body of a coro fn: fn nested cannot suspend the coroutine it is declared in` |

### 3.3 Probe limitations

The probes verified only Goose v2026.6, CLANG64, Windows 11, and the listed cases. They did not verify OS thread exhaustion, timer/cancellation behavior, foreign C-host `goose_init`/export interleaving (already studied in `docs/concurrency-design.md`), multi-core scaling, queue fairness under contention, or crash recovery from a hung native C thread. Retaining a borrowed Goose pointer in a C thread after the extern call returns was not probed because Goose's FFI contract forbids it and such use is undefined/unsafe.

## 4. Execution Model Alternatives

### A. Synchronous handlers with execution contracts

The current event-loop model calls a Goose handler synchronously on the loop thread. Model A adds only a contract: handlers must complete quickly, avoid blocking calls, avoid unbounded CPU work, and check cooperative deadlines at application checkpoints if desired.

Advantages:

- Zero handler API change; preserves existing enum tags, compile-time function values, middleware ordering, and single-owner application state.
- No worker queues, extra stacks, cross-worker copies, or synchronization.
- Simplest to reason about and test; current event loop already implements it.

Limits:

- A budget cannot preempt already-running Goose code. A check after the handler returns is too late; cooperative checks require every application handler/middleware author to obey them.
- A slow/blocking handler delays all connections and all request/response deadline sweeps. No contract can guarantee loop availability against arbitrary Goose handlers.
- Blocking I/O inside a handler is especially harmful if it bypasses the event loop; it should be forbidden or redirected to the event loop.

Suitable only when the product explicitly restricts handlers to short, CPU-light work and accepts that noncompliant handlers can stall the server. Recommended maximum duration values are a product/SLA decision, not invented here; the contract must state that no hard runtime enforcement exists.

### B. Fixed handler-worker tier

The event loop remains the sole owner of sockets, connection slots, request/response buffers, and deadlines. A fixed set of Goose `thread_fn` workers executes application routing/handler work.

Sub-options:

1. **Goose worker threads (`thread_fn`)** — the only way to execute Goose handlers off the loop thread under Goose v2026.6. Requires application-supplied concrete worker entry because workers cannot be generic. Communication uses typed queues of flat copied values. Globals are copied per worker; no shared mutable state.
2. **Native Win32 C worker threads** — feasible only for C-owned work (byte movement, C data structures, timers/queues). They cannot call Goose handlers, exported functions, or the Goose runtime. C threads cannot be the application-handler tier without violating Goose's FFI/thread rules.

For a Goose handler-worker tier:

- `thread_spawn` starts fixed workers; `thread_wait` joins at shutdown.
- `Job` and `Result` must be flat records; `HttpRequest`, `HttpResponse`, and `RouteParams` can cross as copied values (verified in Milestone 8 and re-verified for flat resizable structs). `copy(...)` is required where non-fixed fields are assigned.
- Job/result queues get `qlimit<T>(n)` and `qput` return values are checked. Queue limits count messages, not bytes, so job/result records should carry bounded inline payloads or add an explicit byte budget.
- Worker failure/abort containment does not cancel a hung worker, does not close FFI resources automatically, and is hard to observe without a waiter. `thread_wait` is blocking and has no try-wait.
- Worker count is bounded at startup. No thread-per-request or unbounded queue is acceptable.

Advantages:

- Removes slow/blocking handlers from the I/O loop; loop can keep servicing other connections and deadlines while handlers run on workers.
- Uses verified Goose features (workers, queues, copies) without a new language primitive.
- Bounded workers, queues, and connection slots give an explicit resource ceiling.

Costs and API impact:

- Application must supply a concrete worker entry and dispatch wiring; framework cannot declare a generic `thread_fn` and cannot store runtime function pointers.
- Per-worker globals/router/state are copies. Existing mutable globals (for example REST in-memory data) are not shared; handling state requires an owner/actor protocol or moving state to the event-loop owner, which is not a transparent change.
- Goose worker stacks reserve large address space (about 2 GB per data-stack region default with lazy commit, plus 8 MB native stack); a full Feather pipeline worker used 10 regions and measured thousands of MB to tens of GB virtual per worker in Milestone 8. Worker private commit also grows; fixed small tiers still need explicit budget and measurement.
- No cancellation/timeout preemption of a running Goose handler; timeout closes/rejects the connection but the worker remains occupied until the handler returns.
- Middleware and handlers can stay synchronous inside workers, but any middleware relying on loop-owned mutable application state needs redesign.

### C. Cooperative non-blocking handlers

Handlers would return/continue through explicit states or coroutine yields so the loop can run other connections while a handler waits. Goose has experimental `coro fn`, but:

- Frames are fixed-size, flat, stackless; growable request/response buffers cannot remain in scope across a yield. They must be owned outside the coroutine and referenced explicitly.
- No scheduler, executor, task spawner, cancellation, or hidden allocation exists. The caller must store/resume frames.
- Yield is only in the coroutine body; nested functions and blocks cannot yield. Middleware is a synchronous chain of generic function values; suspending inside middleware/handler composition would require a new state/continuation design across the whole dispatch pipeline.
- Request/response parsing, middleware Before/After ordering, framework errors, and response serialization would need explicit continuation/state-machine APIs. Application handlers would be rewritten into resumable state machines.
- Language/runtime changes would be required for ergonomic async/await or general resumable state across variable-size buffers. This is not a small framework-only change.

A narrow application-defined state machine API could be designed for specific handlers that voluntarily return `NeedMore`, but it would not solve arbitrary blocking Goose code, middleware composition, or existing APIs. Model C is rejected for this milestone.

### Model comparison

| Criterion | A: Synchronous + contract | B: Fixed Goose worker tier | C: Cooperative state machines / coroutines |
| --- | --- | --- | --- |
| Non-blocking loop for slow handlers | No | Yes, while workers and queues have capacity | Only if handlers/middleware are rewritten cooperatively |
| Existing handler/middleware API | Preserved | Requires concrete worker entry and copied router/state wiring | Major API/language redesign |
| Application mutable state | Single owner on loop | Copied per worker; needs owner/actor protocol | Single owner on loop with explicit state |
| Hard timeout/preemption | No | No; timeout only stops waiting on result | Only at cooperative checkpoints |
| Memory cost | Lowest (loop slots only) | High worker stack VA/commit + bounded queues | Moderate per-frame plus external buffers |
| Goose language changes | None | None for workers/queues, but framework/public API addition needed | Yes for practical async/erroneous state |

## 5. Ownership and Synchronization

### 5.1 Verified ownership rules

- Goose values cannot be shared mutably across native threads or Goose workers. `thread_spawn`/queues copy flat values; closures/function values, references, slices, and sockets cannot be queued.
- C receives references/slices only for the duration of an `extern fn` call and must not retain them. A native C thread may touch a borrowed Goose buffer only while the C call is active and C waits/joins before returning (probe verified). Once the call returns, retaining that pointer is unsafe and unsupported.
- C-owned memory can be shared between C threads with Win32 synchronization; Goose receives a copy through FFI/`ffi::bytes`/`ffi::cstr`, not a shared view.
- Exports cannot be called by C that Goose called before returning; native threads cannot call Goose code. Callbacks from C into Goose are not a synchronization channel.
- Goose workers have copied globals/arguments; no locks/atomics/memory ordering exist. Communication is only copied flat queue values and `thread_wait`.

### 5.2 Proposed ownership transfer

| Object | Owner / transfer design | Copy / lifetime restriction |
| --- | --- | --- |
| `HttpRequest` | Loop parses into slot-owned request storage, constructs a flat owned request copy, enqueues a `Job` copy to worker. | Headers/body/target are owned contiguous data; no slices/refs cross. Worker gets a fresh copy; loop copy can be cleared/reused only after enqueue completes. `copy(...)` required for non-fixed fields. |
| `HttpResponse` | Worker constructs the flat owned response value and enqueues a `Result` copy; loop takes the result copy and serializes it into its slot response buffer. | No references to worker stack/state; body/headers bounded by existing HTTP limits; worker must not retain loop buffers. Loop owns response bytes on the wire. |
| `RouteParams` | Fixed limited arrays; copy by value into `Job` (or compute route on worker from request/router copy). | No slices in the record; `get_route_param` returns borrowed slices only during handler dispatch; handler must copy if retaining. |
| Request/response buffers | Loop slot owns inline bounded buffers exclusively. | Never pass raw slot buffer slices to workers or retain in C. Worker job/result uses copied owned values; serialization writes only loop-owned response buffer. |
| Handler context / application state | No shared mutable context. Keep state on the event-loop owner, or define a worker-local copy/snapshot, or move state to a dedicated owner actor with copied messages. | Pointers/references/function values cannot cross. Never assume worker global mutations return to main. |
| Socket handles | Event-loop slot owns every listener/connection handle exclusively; workers never receive socket handles or call socket FFI. | No cross-thread socket close; exactly-once close remains in loop cleanup. Worker never owns connection lifetime. |
| Job record | Loop creates flat `Job { job_id, connection_generation, request, route_metadata }`; queue copies it. | Bounded by request/body/header limits; queue capacity is count-limited, so add per-job byte bound or fixed inline payload. No references to slot state. |
| Result record | Worker creates flat `Result { job_id, connection_generation, status, response }`; queue copies it. | Bounded by response/body/header limits. Loop validates job/generation before use; stale late result discarded without touching a reused slot. |

### 5.3 Synchronization boundaries and hazards

- Worker queues are the only cross-thread transfer. Each queue is per element type for the program; distinct job/result types are required. `qput` is nonblocking and may refuse when full; every refusal must be checked.
- Jobs/results are copies; no shared mutable memory, so no locks are needed inside Goose. C-side native workers could use Win32 synchronization only for private C data, not application handlers.
- Mutable shared state hazards: worker globals copy at spawn; existing app globals mutate independently in each worker and main. Queueing an `HttpRequest` copy does not share parser buffers; route catalog/router copies must be owned per worker or replicated deterministically.
- Function values cannot be stored in job/result records; dispatcher identity comes from the application worker entry's concrete compile-time functions. Passing a handler tag requires an application-defined flat tag representation or worker-side routing with its own router copy.
- Exactly-once cleanup invariant: only the loop closes sockets. A worker result can request close/response but cannot close. Loop cleanup closes each accepted slot handle once; late results are discarded by generation token; rejected/closed slots never match future jobs.

## 6. Event Loop Integration

### 6.1 Lifecycle with a handler-worker tier

1. Event loop accepts a connection and reads a complete bounded request into slot storage, enforcing request deadline.
2. Loop parses via `parse_request` and builds an owned flat `Job` copy (request + connection/job generation token + route metadata if routing is done on loop). Slot transitions to `HandlerQueued`.
3. Loop attempts `qput(job)` nonblocking. If refused (job queue full), loop applies overload policy: immediately return a bounded 503 (request is fully parsed, no unread body if Content-Length exact) or close/shed with metrics. It must not block waiting for queue space.
4. A fixed worker dequeues a job with `qget<Job>()`, runs its application-supplied routing/middleware/handler chain, and builds a flat result. Worker never touches sockets or loop buffers.
5. Worker attempts `qput(result)` nonblocking. Result queue capacity must be provisioned so each checked-out job has a result slot; if `qput` still fails, worker records a failure/uses a reserved slot or aborts the job path, and loop timeout eventually closes the connection. No silent hang is allowed.
6. Loop drains results each poll tick (bounded number) or via readiness/timeout ticks. It checks `job_id` and `connection_generation`/slot state:
   - Matching active slot and handler status ok: loop serializes `HttpResponse` with `serialize_response_checked`, transitions slot to `WritingResponse`, and sends with existing nonblocking/partial-send/response deadline logic.
   - Handler returned false: map to existing 500 response/close policy.
   - Serialization failure: send zero bytes and close (existing rule).
   - Stale/late result (slot reused/closed or generation mismatch): discard copy, increment late-result/discard metric, never close a new connection.
7. Loop sends response, observes peer disconnect/send errors, and closes once through the same guarded cleanup helper. Worker has no socket ownership.

### 6.2 Error and edge behavior

- **Handler errors:** worker returns an explicit result status (`Ok`, `HandlerFailed`, `Aborted`, etc.); loop maps failure to existing 500 or close policy. Native C worker threads cannot carry Goose errors except via C return values; Goose worker abort containment cannot guarantee a result.
- **Queue exhaustion:** job queue full must reject/503/close immediately with metric; never block the loop. Result queue full must be prevented by invariant `result_capacity >= max_in_flight_jobs`; if violated, treat as internal failure and bound connection lifetime by timeout, plus diagnostic metric. Queue limits are message counts, not bytes; use fixed/bounded payloads and account for header/body worst case.
- **Handler timeout:** loop starts a monotonic `handler_deadline_ms` when a job is queued or starts executing. On expiry, loop closes/rejects the connection and frees its slot; worker cannot be preempted and continues until it returns. The late result is discarded by generation token. A permanently hung worker stays occupied; pool sizing/health policy must treat that as unavailable capacity, not as a reclaimed thread.
- **Client disconnect during handler:** loop can observe socket closure/error while slot is `HandlerPending`; it closes the slot once, increments peer/disconnect metric, and invalidates the generation token. Worker still finishes the job; result is discarded. Abandoned work still consumes a worker until completion (no cancellation).
- **Server shutdown:** stop accepting; stop dispatching new jobs; choose explicit queued-job policy (reject/close queued connections or drain them); send sentinel jobs to wake workers after their current job; drain/close active responses within bounded policy; wait for workers with `thread_wait` (blocking, no timeout) before closing listener/process cleanup; discard remaining/late results. If a worker is stuck, strict shutdown deadline cannot be guaranteed with Goose workers; process termination would be required as a separate decision.
- **Worker failure/abort:** contained workers report abort only to a waiter; a running worker's failure may lose in-flight results. Loop deadlines bound connection/slot resource lifetime but do not recover the worker slot unless a supervisor can observe completion (no nonblocking wait). FFI resources opened inside a worker remain open on abort.

## 7. Resource Model

No production defaults are chosen in this study. A production configuration must derive explicit bounds and measurements.

- **Worker count:** fixed at startup, `1..configured max`; `hardware_threads()` is only a hint and not a memory measurement. Each Goose worker reserves data-stack address space (default 2 GB per region, full Feather pipeline probe used 10 regions) plus an 8 MB native stack; Milestone 8 measured roughly 30 GB virtual address space for one full pipeline worker and about 658 MB private commit for 64 workers (snapshot, not a guarantee). A small fixed worker tier still requires stack/memory budget verification.
- **Job queue capacity:** `J` flat job records, each bounded by max request limits (`16,384` bytes request + headers/route metadata) and copy overhead. Memory bound is approximately `J × max_job_bytes` plus queue/runtime overhead. `qlimit<Job>(J)` counts records, not bytes, so prefer fixed/inline bounded records or enforce an explicit byte ceiling.
- **Result queue capacity:** `R` flat result records, each bounded by max response limits (`16,384` bytes response/body). Enforce `R >= max_in_flight_jobs` (or allow one reserved result slot per checked-out worker/slot) to make result enqueue non-dropping. `R × max_result_bytes` is the result-copy ceiling.
- **Maximum in-flight handlers:** bounded by `min(connection_capacity, worker_count + J + R)`; practically each in-flight job corresponds to one slot. With `ConnectionSlot[64]` and configurable small `J/R`, no unbounded accumulation is possible. Slot state must retain capacity while result pending/response writing.
- **Per-job memory:** request copy + metadata + (if loop routes) params tags; result copy response; worker stack memory is shared across jobs processed by that worker, not per-job allocated, but app-local allocations inside a handler are unbounded by the framework and must respect Goose limits/application code.
- **Backpressure:** bounded connection slots + nonblocking `qput` refusal + bounded job/result queues. If handlers are slower than arrivals, queue/heap pressure is rejected or connections closed/503; loop never blocks on worker queue. Worker count can be smaller than connection count; idle sockets remain bounded by slot buffers.
- **Handler execution timeout:** loop-side deadline bounds connection/slot/result wait, but not running Goose code or worker occupancy. Effective capacity is reduced by each abandoned/stuck job until it returns. A production health policy must define how stuck worker capacity is handled (process restart, admission stop, or no guarantee).
- **Shutdown deadline:** loop can stop dispatch and close connections within a deadline, but `thread_wait` has no timeout and workers cannot be cancelled. A strict wall-clock shutdown guarantee requires a process boundary or a future cancellation/isolation primitive; otherwise shutdown is only bounded when handlers return promptly.

## 8. Shutdown and Error Handling

Detailed requirements for a future worker tier:

1. **Admission stop:** stop accepting new connections and stop dispatching new jobs; existing slots retain their deadlines.
2. **Queued jobs:** either reject/close queued slots and drain the job queue via `qpoll` (discarding requests without executing) or drain all queued jobs if a graceful policy is chosen. Both need explicit accounting; default should reject/close to bound shutdown.
3. **Running jobs:** send one stop/sentinel job per worker (or use a stop flag in a flat control record processed between jobs). Workers finish current job and exit after sentinel. No cancellation exists; a hung handler prevents orderly join.
4. **Result draining:** loop continues draining bounded result messages and either sends responses within shutdown policy or closes slots once. Late results for closed slots are discarded by generation token.
5. **Join and cleanup:** call `thread_wait` for each worker; only after all workers have returned close listener and run `event_cleanup`. Never call Goose cleanup from a native C thread or call exported Goose functions from workers.
6. **Failure:** if worker abort/hang prevents join within policy, report failure and treat process termination/restart as external escalation; do not claim exactly-once cleanup for FFI resources opened inside aborted workers. Exactly-once socket close remains guaranteed only for loop-owned sockets.

## 9. Recommended Design

**Recommendation:** For any event-loop production path that must run arbitrary or potentially slow Goose handlers, use **Model B — a fixed Goose `thread_fn` handler-worker tier** with the event loop as sole owner of sockets, slots, request/response buffers, deadlines, and cleanup. Keep Model A only as a documented contract for applications that guarantee short non-blocking handlers; do not present it as protection against slow handlers. Reject Model C pending Goose language/runtime changes.

Required shape of the recommended design:

- Application supplies a concrete top-level `thread_fn` worker entry (or a concrete wrapper around a generic framework helper) because generic `thread_fn` is rejected. The worker entry owns dispatch for the application's concrete handler/middleware types and function values; the event loop cannot dynamically call arbitrary stored handler function values from a worker.
- Event loop parses/validates requests, owns all sockets and buffers, creates flat bounded `Job` copies with job/slot-generation tokens, dispatches nonblocking to bounded queues, and serializes returned `HttpResponse` values with existing checked serializer and send state machine.
- Workers execute routing/middleware/handler logic with their own copied router/state snapshot, return flat `Result` copies, and never touch sockets or loop buffers. Application state that must be shared across handlers is an explicit single-owner actor/state problem, not a worker global.
- Bounded queues, fixed worker count, admission/overload policy, handler timeout (loop-side only), generation-based late-result discard, and shutdown sentinel/join protocol are mandatory. Strict handler preemption and strict shutdown deadline are not available and must be stated as limitations.
- Native C worker threads are not used for Goose handler execution; C remains limited to nonblocking socket readiness/data movement and optional C-private primitive support.

This design is additive and can coexist with the existing sequential server: `listen`/`listen_config` and current generic dispatch remain unchanged. It requires separate public API and architecture approval because it introduces a new execution mode, concrete worker-entry contract, queues, additional resource limits, and state semantics.

## 10. Implementation Phases

These phases are proposed only; none are authorized or scheduled by this study.

### Phase 0 — Product/contract decision

- Decide whether event-loop concurrency with slow handlers is required and whether handler state must be shared/actor-owned or stateless.
- Approve a bounded worker-tier public API shape, concrete worker-entry convention, lifetime/state contract, and shutdown policy. Do not invent production defaults.

### Phase 1 — Isolated worker/queue prototype

- Build an experimental-only program with a concrete application `thread_fn` worker entry, fixed worker count, flat bounded `Job`/`Result` types, checked `qput`/`qget`, and copied `HttpRequest`/`HttpResponse`/router ownership.
- Verify queue-full, worker abort, late result, client disconnect, timeout, and shutdown behavior on loopback; measure worker VA/commit and queue memory.

### Phase 2 — Event-loop worker integration in experiments

- Add `HandlerQueued`/`HandlerPending` slot states, generation tokens, result polling, serialization/send handoff, late-result discard, and bounded overload policy to the experimental event loop only.
- Test slow/blocked handlers alongside fast clients, multiple workers, deadline expiry, queue saturation, disconnect during handler, worker abort/failure, and shutdown with full capacity.

### Phase 3 — API and documentation proposal (only if approved)

- Define additive production types/API classification, worker entry documentation, state ownership rules, handler execution budget/timeout semantics, queue/resource limits, and shutdown guarantees.
- Preserve existing sequential server and public wrappers; do not enable worker tier by default or imply language-level preemption.

## 11. Risks and Unresolved Questions

- **No handler preemption or cancellation:** `thread_wait`/Goose workers cannot kill a running Goose handler. A stuck handler permanently consumes a worker until process restart; timeout only frees loop slot/connection state.
- **Generic worker gap:** `thread_fn` cannot be generic; Worker public API must force application-specific concrete entry wiring, duplicating route/state setup across workers or requiring an explicit contract.
- **State semantics:** copied globals mean existing mutable application state (for example REST CRUD) is not coherent across workers. A worker actor/queue protocol is a larger architecture decision.
- **Memory/VA cost:** Goose worker data-stack reservations and private commit are high; worker count/queue budgets need measurements on target hosts. Queue limits count messages, not bytes; unbounded variable-size headers/body copies could exceed intended byte bounds unless bounded explicitly.
- **Failure visibility:** no nonblocking worker status/try-wait in Goose; detecting an aborted/hung worker without blocking the loop is unresolved. FFI resources in aborted workers are not guaranteed closed.
- **Shutdown guarantees:** loop can bound its own close/drain path, but cannot guarantee bounded join if a Goose worker is stuck. Process-level isolation/restart is an unresolved operational requirement.
- **Middleware/state ownership:** middleware/handler chain runs synchronously inside a worker; any middleware needing loop-owned state or cooperative waiting requires redesign or restricted contract.
- **Queued request data:** request/response copies and queue order/fairness need stress tests; queue message fairness and byte accounting remain unverified beyond basic probes.
- **Unverified production scale:** no multi-core throughput, long-duration worker soak, fault injection, or two-machine network test was performed for this design study.
- **Public API risk:** adding worker entry/queue types exposes Goose declarations (no privacy/re-export); classification and compatibility review are required before implementation. `PRD.md` remains unchanged until separately approved.
