# Feather Event Loop Feasibility Prototype

Status: isolated Milestone 9 feasibility experiment with Milestone 10 reliability and stress validation. It does not modify `src/`, the public API, `PRD.md`, existing examples, or existing tests. The sequential production server remains the only supported server.

This directory tests whether Feather can serve multiple simultaneous TCP connections on one Goose thread with a bounded event-driven I/O loop and a small non-blocking Winsock C sidecar. The loop keeps HTTP parsing, status mapping, serialization, deadlines, and cleanup decisions in Goose. C performs only Winsock initialization/cleanup, non-blocking socket operations, readiness polling, and byte movement.

## Files

| File | Purpose |
| --- | --- |
| `tcp_event.h` / `tcp_event.c` | Experimental C transport: bounded non-blocking Winsock2 primitives. |
| `event_loop.build` | Package sidecar compiling `tcp_event.c` and linking `ws2_32`. |
| `connection.goose` | FFI declarations, configuration, summary counters, per-slot buffers, read/parse/handler/serialize/send/close transitions. |
| `event_loop.goose` | Fixed slot table, readiness poll loop, accept/overflow policy, deadline sweep, shutdown cleanup. |
| `tests/tcp_event_c_test.c` | Strict C tests compiled with `-std=c11 -O2 -Wall -Wextra -Werror`. |
| `tests/event_loop_test.goose` | Goose assert tests for config validation, request responses, parse errors, handler failure, serializer failure, size limit, deadlines, overflow, and cleanup accounting. |
| `tests/event_loop_server.goose` | Prototype server with CLI configuration and `/fast`, `/slow`, `/big`, `/fail` routes. |
| `tests/event_loop_client.c` | Single-threaded test/benchmark client using non-blocking sockets and `select`; no threads. Supports slow-read, malformed batches, cycles with expected status, and `EVENT_LOOP_CLIENT_ADDR` for non-loopback local testing. |
| `tests/event_loop_integration.ps1` | Milestone 9 loopback integration scenarios and summary assertions. |
| `tests/event_loop_benchmark.ps1` | Measurements against the existing synchronous reliability server. |
| `tests/event_loop_backpressure.ps1` | Real slow-reader, partial-send, `WSAEWOULDBLOCK`, response-deadline, slot-recovery, and partial-disconnect checks. |
| `tests/event_loop_fairness.ps1` | Slow-reader/fast-client latency, multiple partial responses, churn, simultaneous readiness, and capacity-pressure checks. |
| `tests/event_loop_soak.ps1` | Bounded Milestone 10 mixed-workload soak with process-memory before/after sampling and summary assertions. |
| `tests/event_loop_long_soak.ps1` | Extended Milestone 11 mixed-workload soak: repeated fast/slow/partial/disconnect/overflow/deadline waves with time-series memory sampling. |
| `tests/event_loop_handler_blocking.ps1` | Synchronous handler blocking: single/multiple slow handlers, fast-client impact, and request/response deadline delay during handler execution. |
| `tests/event_loop_overload.ps1` | Capacity-exhaustion rejection behavior with idle vs partial-request overflow clients. |
| `tests/event_loop_shutdown.ps1` | Bounded shutdown with idle, partial-request, partial-response, and full-capacity active slots. |
| `tests/event_loop_nonloopback.ps1` | Same-host non-loopback interface checks when a preferred non-loopback IPv4 address exists. |
| `tests/event_loop_transport_probe.ps1` / `tests/transport_backend_probe.c` | Strict C probe comparing `select` and `WSAPoll` readiness polling at 65 handles. |
| `tests/event_loop_milestone10_helpers.ps1` | Shared PowerShell helpers for the Milestone 10/11 scripts. |

## Build and run

Use PowerShell from the repository root:

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
goose check experiments/event_loop/connection.goose
goose check experiments/event_loop/event_loop.goose
goose check experiments/event_loop/tests/event_loop_test.goose
goose check experiments/event_loop/tests/event_loop_server.goose

& $cc -std=c11 -O2 -Wall -Wextra -Werror experiments/event_loop/tests/tcp_event_c_test.c -lws2_32 -o experiments/event_loop/tests/tcp_event_c_test.exe
.\experiments\event_loop\tests\tcp_event_c_test.exe

goose build experiments/event_loop/tests/event_loop_test.goose --cc $cc -o experiments/event_loop/tests/event_loop_test.exe
.\experiments\event_loop\tests\event_loop_test.exe

goose build experiments/event_loop/tests/event_loop_server.goose --cc $cc -o experiments/event_loop/tests/event_loop_server.exe
& $cc -std=c11 -O2 -Wall -Wextra -Werror experiments/event_loop/tests/event_loop_client.c -lws2_32 -o experiments/event_loop/tests/event_loop_client.exe
.\experiments\event_loop\tests\event_loop_integration.ps1
.\experiments\event_loop\tests\event_loop_backpressure.ps1
.\experiments\event_loop\tests\event_loop_fairness.ps1
.\experiments\event_loop\tests\event_loop_soak.ps1
.\experiments\event_loop\tests\event_loop_long_soak.ps1
.\experiments\event_loop\tests\event_loop_handler_blocking.ps1
.\experiments\event_loop\tests\event_loop_overload.ps1
.\experiments\event_loop\tests\event_loop_shutdown.ps1
.\experiments\event_loop\tests\event_loop_nonloopback.ps1
.\experiments\event_loop\tests\event_loop_transport_probe.ps1
```

For the benchmark, also build the existing synchronous server:

```powershell
goose build tests/reliability_server.goose --cc $cc -o tests/reliability_server.exe
.\experiments\event_loop\tests\event_loop_benchmark.ps1
```

The Milestone 9 integration script uses ports `18084` through `18088`; the benchmark uses `18083`, `18090`, `18091`, `18092`, and `18093`. Milestone 10/11 scripts use `18110`-`18112` (backpressure), `18120`-`18124` (fairness), `18130` (short soak), `18150`-`18153` (handler blocking), `18160` (overload), `18170` (shutdown), `18180` (long soak), and `18140` (non-loopback local address). The transport probe does not bind a fixed port. Free those ports before running. Remove generated `.exe` files after running.

## Trigger model and state machine

`run_event_loop<HandlerF>(listener, config, max_requests, max_runtime_ms, summary, out_error, HandlerF)` is called with a compile-time handler function value. This preserves Feather's generic handler dispatch without storing function values in runtime data.

Each `ConnectionSlot` has a state, handle, lengths, offsets, deadlines, and two inline bounded buffers (`16,384` bytes each, reused from Feather's request/response limits). States are `Free`, `ReadingRequest`, `RequestReady`, `Processing`, `WritingResponse`, and `Closing`. `RequestReady` and `Processing` are transient states inside the synchronous dispatch step.

1. `Free` slots are claimed after accept; the listener is drained in bounded batches up to 16 accepts per poll tick.
2. A new slot starts in `ReadingRequest` with an absolute `request_deadline_ms = now + request_timeout_ms` when timeouts are enabled.
3. Readable slots call `recv` and incrementally parse. A complete request is dispatched synchronously via the existing `parse_request`, handler function, and `serialize_response_checked`.
4. A valid response moves to `WritingResponse` and calls non-blocking `send` in bounded slices of at most 1024 bytes. Partial writes advance the offset; `WSAEWOULDBLOCK` returns to the poll loop and waits for `WRITABLE`.
5. A fully sent response closes the slot. Errors, deadlines, malformed requests, handler failures, serializer failures, or peer disconnects also close through one guarded `close_connection_slot` helper. A slot handle is reset to zero after close, so a slot cannot close a handle twice.
6. On loop exit, every non-free slot is closed, then the listener is closed, then `event_cleanup` runs after `run_event_loop` returns.

## HTTP behavior preserved from production

- `parse_request` and `serialize_response_checked` are reused unchanged.
- Parse errors use Feather's existing parser status mapping.
- Handler `false` produces a `500` response and increments `handler_failures`.
- Serializer failure writes no bytes and closes the connection, preserving the zero-partial-output rule.
- A request buffer that reaches its configured limit while incomplete receives `413 Content Too Large` if the response fits.
- Request and response buffer sizes are validated against `MAX_HTTP_REQUEST_LEN` and `MAX_HTTP_RESPONSE_LEN` (16,384 bytes).
- Every connection handles one request and closes; keep-alive and pipelining are out of scope.

## Connection capacity and failure policy

`EventLoopConfig` is validated before serving:

| Field | Valid range / behavior |
| --- | --- |
| `capacity` | `1..64` (`EVENT_MAX_CONNECTIONS`) |
| `max_request_len` | `1..16384` |
| `max_response_len` | `1..16384` |
| `request_timeout_ms` | `>= 0`; `0` disables the request deadline |
| `response_timeout_ms` | `>= 0`; `0` disables the response deadline |
| `poll_interval_ms` | `1..1000`; default `25` |
| `test_send_buffer_bytes` | Test-only `SO_SNDBUF` override: `0` disables; `1..1048576`; not exposed by production API |

Worst-case slot storage is about `64 × (16,384 × 2 + metadata)`, roughly 2 MB, embedded in the fixed slot array. Invalid configuration returns a negative experimental error code before accepting connections. The test-only send-buffer setting is applied immediately after accept to stress partial responses; normal serving leaves it at `0`.

When all slots are busy, the loop still drains pending listener accepts and immediately accepts and closes excess sockets. Rejected sockets are counted in `rejected_connections` and `closed_connections`; no unbounded accept queue exists in Goose. Observed client behavior is either EOF or Winsock `WSAECONNRESET` if the client sent unread bytes before the immediate close. Sending a `503` (or temporarily stopping accepts) is not implemented.

## Readiness backend choice: `select` vs `WSAPoll` vs IOCP

The prototype keeps `select` in `tcp_event.c`:

- It is the simplest Winsock readiness mechanism verified on this toolchain and loopback.
- `FD_SETSIZE` is defined to `256` before `<winsock2.h>`. A static assertion checks it equals `FEATHER_EVENT_MAX_HANDLES`; the C poll validates `handles.len <= 256` and rejects zero/invalid handles or interest bits. With `capacity <= 64`, the loop polls at most 65 handles (listener plus connections).
- The caller owns bounded handle/interest/readiness buffers. C retains no Goose pointers, allocates no heap memory, and has no mutable global state.
- `select` builds three `fd_set` sets per call and scans handles, so cost is O(handles). One listener plus 64 connections is small on this target. The loop also uses a monotonic `GetTickCount64` clock and a poll timeout bounded by the nearest active deadline, `poll_interval_ms`, and any `max_runtime_ms` control limit.
- Windows `select` only reports readiness; `recv`/`send` still need non-blocking error handling for `WSAEWOULDBLOCK`, interrupts, resets, and partial sends.

Milestone 10 added a strict C comparison probe at 65 handles (`tests/event_loop_transport_probe.ps1`). Three runs of 5,000 zero-timeout polls measured:

| Run | `select` average | `WSAPoll` average | Readiness result |
| --- | --- | --- | --- |
| 1 | 8.768 µs | 19.973 µs | Both reported the single ready server |
| 2 | 10.513 µs | 22.385 µs | Both reported the single ready server |
| 3 | 7.849 µs | 16.680 µs | Both reported the single ready server |

This is a same-host loopback snapshot, not a general performance claim; a later validation run measured `13.864 µs` for `select` versus `14.583 µs` for `WSAPoll` (host scheduling variance, same ordering), but it shows no reason to replace `select` at the current 65-handle bound.

| Criterion | `select` (current) | `WSAPoll` | IOCP / overlapped I/O |
| --- | --- | --- | --- |
| Scaling | O(handles) rebuild and scan; bounded by `FD_SETSIZE` (256 here), practical at 65 | O(handles); no `fd_set` cap; scales further than `select` | Completion-based, no readiness scan; scales to many handles |
| Polling overhead | Measured ~8-10.5 µs per zero-timeout poll at 65 handles | Measured ~16.7-22.4 µs per zero-timeout poll at 65 handles | Kernel completion queue; needs overlapped operations and completion retrieval |
| Memory | Caller-owned `fd_set` and handle arrays; fixed stack use | Caller-owned `WSAPOLLFD` array; fixed stack use | Requires persistent per-operation buffers, completion structures, and C-side ownership/lifetime tracking |
| Implementation complexity | Low; simple non-blocking readiness loop | Low-to-medium; Windows-specific error/reporting corners need probes | High; native completion event, overlapped buffers, cancel/close races, and possible worker thread coordination |
| Goose FFI compatibility | Direct flat handles/arrays; no retained pointers | Direct flat handles/arrays; `WSAPOLLFD` would be packed/unpacked in C | Would need C-side buffer/queue state and callback/export design blocked by Goose FFI/thread rules |
| Ownership/lifetime | Caller owns sockets and buffers; C retains nothing | Same as `select` | C must retain buffers, operations, and handles across calls; falls outside current boundary |
| Error handling | Requires explicit `WSAEWOULDBLOCK`, reset, interrupt, partial-send handling | Same, plus Windows-specific `WSAPoll` failure-reporting behavior to verify | Error arrives on completions; close/cancel races and partial completion bookkeeping are harder |
| Portability | Winsock and POSIX forms differ in limits/semantics | Windows-only-ish API with platform differences | Windows-only |
| Recommendation | Keep for current experiment and 65-handle cap | Candidate only if capacity grows and measured polling cost matters; needs dedicated behavior/error tests first | Do not introduce without a separate architecture decision and C boundary expansion |

`WSAPoll` was not used because the measured 65-handle cost is higher than `select` on this host and its Windows behavior/error-reporting corners need dedicated probes before relying on it. IOCP/overlapped I/O would require native completion queues/threads and C-side buffer ownership, crossing the prototype's small C boundary and needing a separate architectural decision.

## Deadlines, partial I/O, and cleanup

- A request deadline is fixed at accept time. Trickle bytes never extend it. The deadline sweep runs before each poll, and the poll timeout is shortened to the nearest active deadline.
- The response deadline starts when response sending begins and is never extended by send progress. Milestone 10 demonstrated real end-to-end partial response transmission: the test server's test-only `SO_SNDBUF=512` plus a client `SO_RCVBUF=512` and 1024-byte Goose send slices forces `WSAEWOULDBLOCK` on the 8086-byte `/big` response. A healthy slow reader received the full response with `partial_response_sends=7` and `send_blocked_events=4`; a progress-making slow reader closed on the 250 ms response deadline with `response_deadline_closes=1` and released its sole slot for a fast request in about 1.1 ms. A client reset during partial transmission produced `send_errors=1`, `partial_response_sends=3`, `send_blocked_events=1`, and exactly-once close accounting.
- `recv` returns `> 0` bytes, `0` EOF, or `-1` with an error code. `send` returns bytes sent or `-1` with an error code; `WSAEWOULDBLOCK` is reported through the error out-parameter so Goose can wait for writability.
- `accept` returns `1` accepted, `0` would-block, or `-1` error. The loop retries `WSAEINTR`, drains accepts in bounded batches, and applies the overflow policy above.
- C validates invalid ports, handles, arguments, slice lengths, handle limits, and timeouts before system calls. Handles are encoded as `SOCKET + 1` so zero means invalid.
- `event_init` calls `WSAStartup(2.2)` and verifies the negotiated version; `event_cleanup` calls `WSACleanup`. Tests run repeated init/cleanup and repeated listen/close cycles.
- Shutdown closes all active slots, then the listener, counts close errors, and preserves the primary loop error rather than letting cleanup overwrite it.

## Tests and scenarios exercised

`tests/tcp_event_c_test.c` covers repeated init/cleanup, invalid arguments/handles/slice limits/timeouts, empty poll wait, listen/accept, readiness timeout, multiple pending accepts, partial `recv`/`WSAEWOULDBLOCK`, EOF, forced partial send with `WRITABLE` resumption, close, and repeated listen/close.

`tests/event_loop_test.goose` covers:

- Configuration validation for capacity, request/response limits, timeouts, and poll interval.
- One fast request end-to-end with production client helpers.
- Malformed request `400`, handler failure `500`, and serializer failure close with zero bytes.
- Oversized request `413`.
- Idle request deadline close and slot cleanup.
- Capacity overflow accept-and-close accounting.
- Response deadline sweep directly on a slot.

`tests/event_loop_integration.ps1` runs separate prototype server configurations and asserts server summaries. It covers 14 scenario groups:

1. 8 simultaneous fast clients (plus server-side connect/close accounting).
2. Partial request held open while a fast request completes independently.
3. Malformed request returns `400` and server remains healthy.
4. Handler failure returns `500` and server remains healthy.
5. Large 8 KB response delivered to a slow-reading client.
6. 20 repeated sequential connection cycles with no failures.
7. Slow synchronous handler (`/slow`, 350 ms) blocks a following fast request, measured from the handler start marker.
8. Idle request timeout closes without a response.
9. Trickling one byte at a time is closed at the absolute request deadline, not extended by progress.
10. Client reset during a partial request is cleaned up; a later request succeeds.
11. Client reset while the synchronous handler is pending causes a send failure; a later request succeeds.
12. Client reset after reading part of a response; a later request succeeds.
13. Capacity overflow with 3 clients on capacity 2 accepts 3, rejects 1, closes 3, and times out the 2 occupied slots with exactly-once accounting.
14. Bounded response serialization failure and bounded request limit / malformed requests close cleanly with zero or expected response bytes.

Summary assertions verify `accepted_connections == closed_connections` in every server run, no poll/accept/close errors, and expected deadline, error, and completion counts.

## Measurements

Environment: Windows 11 Home (10.0.26300, build 26300), 12th Gen Intel Core i5-12450HX, 12 logical processors, Goose v2026.6 (runtime `7dae532b125a`), clang 23.1.8 (MSYS2 CLANG64), Winsock2 loopback only. Results are single-host snapshots, not throughput guarantees.

`tests/event_loop_benchmark.ps1` with the 32-client `multi` client (event server: capacity 64, poll 5 ms; synchronous baseline: existing `tests/reliability_server` `/ok`, which serves one connection at a time):

| Trial | Event loop 32 clients `/fast` | Synchronous baseline 32 clients `/ok` |
| --- | --- | --- |
| 1 | 1.234 ms, 25,940 rps, median 0.812 ms | 1.548 ms, 20,672 rps, median 1.030 ms |
| 2 | 1.417 ms, 22,580 rps, median 0.673 ms | 1.344 ms, 23,801 rps, median 0.741 ms |
| 3 | 1.793 ms, 17,851 rps, median 1.075 ms | 1.783 ms, 17,951 rps, median 1.167 ms |

All 32 requests completed in every trial. Because handler work is tiny and loopback is fast, both servers finish 32 requests in about 1–2 ms; this is not a large throughput separation.

The useful separation appears when one connection occupies the synchronous server's single blocking path:

| Scenario | Event loop | Synchronous baseline |
| --- | --- | --- |
| Fast request while another client holds a partial request open (request timeout 500 ms) | 17.162 ms | 482.209 ms |
| Fast request during a 300 ms synchronous handler | 278.399 ms (slow request total 302.381 ms) | Not run in this probe; single-loop blocking is the same limitation |
| 200 sequential connect/request/close cycles | 2,786.268 ms | 2,555.062 ms |

The slow-handler result confirms the architecture's central cost: event-driven I/O does not make a blocking handler concurrent. The event loop keeps other clients progressing while a peer is idle or partial (scenario 2), but a handler that runs for 300 ms blocks every slot until it returns. Sequential cycle time is dominated by Windows loopback connect/close latency and is effectively identical.

## Limitations and unverified behavior

- Single thread only; no worker pool, async/await, threads, or external dependencies.
- One request per connection; no keep-alive, pipelining, TLS, HTTP/2, IPv6, DNS, POSIX, or non-Windows support.
- `select` and `FD_SETSIZE 256`; connection cap 64 is an experimental prototype bound, not a product default.
- C does no HTTP parsing/routing/serialization, no heap allocation, and keeps no retained Goose pointers or mutable global state.
- No graceful signal shutdown or accept timeout. Tests stop via `max_requests` / `max_runtime` control limits; shutdown closes active slots then the listener and calls `event_cleanup`.
- No post-error bounded drain on close. Closing a socket with unread input can cause a Windows reset; rejected overflow clients with unread partial requests observed `WSAECONNRESET`.
- End-to-end partial response testing requires the test-only `test_send_buffer_bytes` (`SO_SNDBUF`) setting, a small client receive buffer, 1024-byte send slices, and the 8086-byte `/big` response. Without a small send buffer, Windows loopback accepts the full 8 KB response into pending buffers and masks `WSAEWOULDBLOCK`. This demonstrates the state machine path on loopback, not arbitrary internet conditions.
- No total handler-time deadline; synchronous slow handlers still block the loop. Slow-reader/manager fairness was measured on loopback at 65 handles; no long-duration (hours/days) soak or two-machine network test was available.
- The soak script samples process working set, private commit, and peak working set for one bounded mixed workload; OS socket buffer memory is kernel-owned and not included in process working set. All measurements are single-host snapshots, not statistical guarantees.

## Milestone 9 conclusion

Continue as an isolated feasibility prototype, not as a production server change. The prototype demonstrates that a bounded single-thread loop preserves Feather's parser/serializer and generic handler model, interleaves slow/partial clients with fast clients, and produces deterministic cleanup accounting. Before any production integration it must address the synchronous handler blocking policy, decide the connection-full policy, define enforceable deadlines/shutdown, and add stress/memory measurements plus a deterministic partial-send test path for the Goose loop. See the Phase 9 findings appended to `docs/concurrency-design.md`.

## Milestone 10 reliability and stress validation

### Methodology and environment

All Milestone 10 tests are inside `experiments/event_loop/` and use scripts with bounded ports, bounded connection counts, bounded runtimes, and deterministic cleanup. Servers run on one Goose thread with the fixed `ConnectionSlot[64]` table; the client tool is single-threaded and non-blocking. Strict C compilation uses:

```powershell
& $cc -std=c11 -O2 -Wall -Wextra -Werror <source.c> -lws2_32 -o <target.exe>
```

Environment: Windows 11 Home (10.0.26300, build 26300), 12th Gen Intel Core i5-12450HX, 12 logical processors, Wi-Fi interface `192.168.0.188/24` with gateway `192.168.0.1`, Goose v2026.6 (runtime `7dae532b125a`), clang 23.1.8 (MSYS2 CLANG64), Winsock2. Results are same-host snapshots, not throughput guarantees; the numbers below are one captured validation run, and reruns varied slightly in scheduling and blocked-send counts.

The backpressure mechanism uses actual sockets, not a simulated blocked-send stub: test server accepted sockets receive `SO_SNDBUF=512` only when `--test-send-buffer-bytes 512` is explicitly passed, the slow-read client sets `SO_RCVBUF=512` before connect, reads fixed small chunks at fixed intervals, and the Goose send path issues 1024-byte non-blocking slices. The C transport test separately keeps the 512 KB forced partial-send/resume test.

### Backpressure evidence

`event_loop_backpressure.ps1` passed on loopback:

| Scenario | Client result | Server summary evidence |
| --- | --- | --- |
| Healthy slow reader, 16 chunks of 512 B every 15 ms | `status=200 response_len=8086 complete=1 body_all_b=1` | `accepted=2 closed=2 completed=2 partial_response_sends=7 send_blocked_events=4`, all error counters `0` |
| Slow reader making progress against 250 ms response deadline, capacity 1 | Partial `response_len=4096`, `complete=0`; a concurrent fast request then succeeded on the freed slot in `1.119 ms` | `accepted=2 closed=2 completed=1 response_deadline_closes=1 partial_response_sends=4 send_blocked_events=2`, `send_errors=0`, close/poll/accept errors `0` |
| Client reset during partial response after reading 64 bytes and holding 100 ms | `DISCONNECT_RESPONSE_CLOSED after_read=64 hold_ms=100` | `accepted=1 closed=1 completed=0 partial_response_sends=3 send_blocked_events=1 send_errors=1`, close/poll/accept errors `0` |

The deadline case confirms that a slow reader making progress cannot extend the absolute response deadline: the slot was released and reused while the old client was still draining already-buffered bytes. Client-observed EOF can trail the server close while kernel-received bytes remain; tests therefore assert both server summary and slot recovery.

### Fairness measurements

`event_loop_fairness.ps1` passed. Raw measurements (each `multi` output includes median/p95/min/max client completion latency in ms):

| Scenario | Result |
| --- | --- |
| One slow reader held in partial response + 3 trials of 16 fast clients | Trial 1: 16/16, median 0.541, p95 0.872, max 0.872 ms, 17,571 rps. Trial 2: 16/16, median 0.497, p95 0.740, max 0.740 ms, 21,044 rps. Trial 3: 16/16, median 0.518, p95 0.863, max 0.863 ms, 17,600 rps. Slow reader completed full 8086 B. Server summary `accepted=49 closed=49 completed=49 partial=7 blocked=5`. |
| Four partially transmitted responses + 12 simultaneous fast clients | 12/12, median 0.543, p95 0.795, max 0.795 ms, 13,960 rps. All four slow readers reported `complete=1 response_len=8086`. Summary `completed=16 partial=28 blocked=20`. |
| 100 sequential connect/request/close cycles during one partial slow reader | 100/100 in 1,355.680 ms; slow reader completed full response. Summary `completed=101 accepted=101 closed=101`. |
| Simultaneous request readiness, 3 trials of 32 clients | Trial 1: 32/32, max 1.467 ms, 21,107 rps. Trial 2: 32/32, max 1.093 ms, 28,617 rps. Trial 3: 32/32, max 1.453 ms, 21,472 rps. Summary `completed=96`. |
| Capacity pressure at capacity 4 while 4 partial slow readers occupy all slots | Overflow client rejected with EOF/reset and `response_len=0` in 19.561 ms; all 4 slow readers completed; recovery `/fast` returned 200. Summary `accepted=6 rejected=1 closed=6 completed=5 partial=28 blocked=20`, no accept/poll/close errors. |

No slow-reader starvation or unfairness requiring a scheduler change was observed at the tested 65-handle bound. The send loop is bounded to at most 16 slices per dispatch (16 KB response ceiling / 1 KB slice), and readiness is re-evaluated per poll tick.

### Soak and memory measurements

`event_loop_soak.ps1` ran a bounded mixed workload (`capacity=16`, `request_timeout=400 ms`, `response_timeout=5000 ms`, test send buffer 512): 5 waves of 40 fast connection cycles (200), 40 malformed requests, 30 handler failures, 16 concurrent healthy slow readers at capacity saturation plus 4 overflow rejections and 16 recovery clients, 4 partial-request idle timeout closes overlapped with 8 fast clients, and one final request. Total expected completed requests: 311. Server summary:

```text
accepted_connections=319 rejected_connections=4 closed_connections=319 completed_requests=311
parse_error_responses=40 handler_failures=30 request_deadline_closes=4
partial_response_sends=112 send_blocked_events=80
serialization_failures=0 response_deadline_closes=0 receive_errors=0 send_errors=0
peer_disconnects=0 accept_errors=0 poll_errors=0 close_errors=0
```

Active connections at end = `accepted - closed = 0`; exactly-once close accounting held.

Process memory sampled through the PowerShell `Process` object (Windows reports MB; values shown with decimal points):

| Sample | Working set | Private commit | Peak working set |
| --- | --- | --- | --- |
| Initial ready | 8.457 MB | 10.789 MB | 8.457 MB |
| After cycle wave 1 | 8.500-8.512 MB | 10.801-10.812 MB | 8.512 MB |
| After cycle waves 2-5 / malformed / failures / saturation | 8.512 MB | 10.812 MB | 8.512 MB |
| After workload | 8.523 MB | 10.824 MB | 8.523 MB |
| After 300 ms idle | 8.523 MB | 10.824 MB | 8.523 MB |

Observed delta: working set `+0.066 MB`, private `+0.035 MB`, idle private delta `0.000 MB`. This single bounded run shows allocator/OS warm-up then stabilization; it does not prove long-duration absence of leaks. Kernel socket-buffer memory is not part of process working set, and one working-set measurement alone is not treated as leak evidence.

### Real-network testing status

A second machine was not available in this environment. The host has one preferred non-loopback IPv4 Wi-Fi interface (`192.168.0.188/24`, gateway `192.168.0.1`). `event_loop_nonloopback.ps1` bound the experimental server to that local address and ran slow-reader/fast-client interleaving, 8 concurrent clients, partial-response disconnect, capacity-pressure overflow with 8 slow readers, and recovery. It passed with `accepted_connections=24 rejected_connections=1 closed_connections=24 completed_requests=22 partial_response_sends=66 send_blocked_events=46 send_errors=1`.

That is **same-host non-loopback local-address testing**, not two-machine validation; it does not establish behavior through a second NIC/host, firewall, packet loss, reordering, or real internet conditions. No claim is made for those environments.

### Transport comparison summary

The focused comparison is in the readiness section above. On this host at 65 handles, `select` measured 7.849-10.513 µs/poll versus `WSAPoll` 16.680-22.385 µs/poll; both detected the single readable socket. `select` keeps the smallest FFI-compatible boundary and current O(65) cost is small. `WSAPoll` remains a candidate only if capacity grows and behavior/error tests are added; IOCP is not recommended without a separate architectural decision because it needs persistent C-side buffers, completions, and lifetime/ownership machinery.

### Newly discovered defects and harness fixes

- No server connection-accounting, close-once, or starvation defect was found in the Milestone 10 scenarios.
- The Milestone 9 send path attempted the entire remaining response in one `send`; Windows loopback buffered small responses too readily to expose backpressure. Milestone 10 bounded experimental sends to 1024-byte slices and added the test-only `SO_SNDBUF` control so real partial sends and `WSAEWOULDBLOCK` occur without changing production code.
- Test harness fixes during Milestone 10: removed a duplicate `FD_SETSIZE` definition, corrected slow-reader response `Content-Length` parsing, added partial-deadline/reset modes, and added `--bind-ip`/`EVENT_LOOP_CLIENT_ADDR` local-address support. These are experimental test changes only.

### Remaining risks and Milestone 11 recommendation

- **Continue as an isolated experiment; do not integrate into production.** The evidence supports extending validation rather than approving production concurrency.
- **Remaining risks:** real two-machine/network conditions are untested; no graceful signal shutdown or accept timeout; connection-full policy remains accept-and-close (no `503`); no handler/middleware runtime deadline; partial response/deadline behavior at the 16 KB cap required test-only socket tuning and may differ on real networks; no long-duration soak; kernel socket-buffer memory and multi-core/fairness under heavy load are not measured.
- **Milestone 11 should:** run a two-machine/LAN-validation track if an environment can be provided, test larger network fault/latency variability, decide whether a production connection-full policy and handler time bound are required, and keep any production API/architecture change behind a separate approval. If no new requirement is approved, keep this as documented feasibility evidence only.

## Milestone 11 production readiness assessment

Milestone 11 keeps the event loop isolated. No production `src/`, `PRD.md`, or public API changes were made. The assessment adds only experimental scripts and documentation.

### Extended long-duration soak

`event_loop_long_soak.ps1` extends the Milestone 10 soak with six repeated mixed waves. Configuration: `capacity=4`, `request_timeout=300 ms`, `response_timeout=1000 ms`, `poll_interval=5 ms`, test-only `SO_SNDBUF=512`, `max_requests=469`, `max_runtime=120 s` fallback. Each wave runs 50 fast connection cycles, 10 malformed requests, 10 handler-failure cycles, one healthy slow reader, one partial-response disconnect, two partial-request timeout holds plus two fast clients, four slow readers at full capacity plus one overflow rejection, one slow reader closed by the response deadline, and one recovery request. Recorded duration: `27.048 s`.

```text
LONG_SOAK_SUMMARY ok=true error=0
accepted_connections=499 rejected_connections=6 closed_connections=499 completed_requests=469
parse_error_responses=60 handler_failures=60 serialization_failures=0
request_deadline_closes=12 response_deadline_closes=6
receive_errors=0 send_errors=6 partial_response_sends=264 send_blocked_events=180
peer_disconnects=0 accept_errors=0 poll_errors=0 close_errors=0 ticks=3574
```

Memory samples over the run: initial working set `8.461 MB`, private commit `10.789 MB`; after workload `8.516 MB`, private `10.812 MB`; peak working set `8.516 MB`; deltas `+0.055 MB` and `+0.023 MB`; 300 ms idle private delta `0.000 MB`. Active connections at end = `accepted - closed = 0`. Memory stayed flat after initial warm-up, but this is one bounded 27-second run and does not establish leak-free long-term behavior; kernel socket-buffer memory is not process working set.

### Network validation status

No second machine was available/controlled for Milestone 11. No LAN or two-machine HTTP validation was executed, and the Milestone 10 same-host non-loopback local-address test is **not** substituted as LAN validation. The host network environment is one Wi-Fi interface `192.168.0.188/24`, gateway `192.168.0.1`; no firewall or second-host topology was tested. LAN validation still requires a second host, recorded topology/firewall conditions, concurrent/slow/partial/disconnect/overflow/recovery scenarios, and observed network conditions.

### Synchronous handler blocking analysis

`event_loop_handler_blocking.ps1` passed:

| Scenario | Measurement |
| --- | --- |
| One `/slow` handler (`slow_ms=400`) plus fast request | Fast request `340.539 ms`; slow request `425.482 ms`; `accepted=2 closed=2 completed=2`, errors `0`. |
| Two simultaneous `/slow` handlers (`slow_ms=300`) plus fast request | Fast request `584.025 ms`; slow clients max `606.511 ms`; `completed=3`, errors `0`. |
| Request deadline `250 ms` during `600 ms` handler | Held partial request closed after `647.139 ms` (`request_deadline_closes=1`), not at 250 ms; recovery fast request succeeded. |
| Response deadline `250 ms` during `600 ms` handler | Slow-reader observed partial close after `681.104 ms` with `3072` response bytes; `response_deadline_closes=1`; recovery succeeded. |

All deadline sweeps and polling stop while a synchronous handler runs. A request or response deadline that expires during handler execution is delayed until the handler returns; event-loop progress and all unrelated connections wait for that duration. Handler execution duration is therefore not bounded by request/response deadlines.

While revalidating the Milestone 9 integration script, the timeout/disconnect scenario was found to depend on timing after a peer reset (a response send to a reset socket may either error or complete before the reset is observed). The experimental script now exits that scenario through its bounded `max_runtime`, asserts `accepted=closed=8`, requires send-error evidence, and accepts `completed_requests` in the observed range `3..5`; no server accounting defect was found.

Future approaches evaluated:

- **Cooperative non-blocking handlers:** best loop responsiveness, but Goose v2026.6 has no async/await/task scheduler and coroutine frames cannot hold growable request/response state safely across yields. This requires language/runtime and handler API changes; not a small change.
- **Explicit handler execution budgets:** useful as a timing metric and application contract, but cannot preempt an already-running synchronous Goose function. A budget check can only run before/after or at application-chosen cooperative points; it does not prevent head-of-line blocking.
- **Isolated worker execution:** the only approach that bounds loop blocking while keeping the event loop as the socket owner. It needs an application-supplied concrete worker (Goose `thread_fn` is not generic), bounded copies/queues, single-owner mutable state, and a shutdown/cleanup protocol; it requires separate architectural approval.

Smallest viable future design: keep the event loop as sole socket/state owner, add a strict handler execution budget contract for fast/cooperative handlers, and reserve a later separately approved fixed handler-worker tier for handlers that cannot stay within the budget. Do not add async/await, coroutines, or worker pools in this milestone.

### Connection overload policy evaluation

`event_loop_overload.ps1` filled the only slot with a partial slow reader and compared overflow clients:

| Overflow client | Observed result | Raw client error |
| --- | --- | --- |
| Idle connect, no request bytes | Closed immediately, `0.845 ms`, zero response bytes | `0` (EOF) |
| Connect with partial request bytes | Closed immediately, `1.382 ms`, zero response bytes | `10054` (`WSAECONNRESET`; a rerun observed `10053` `WSAECONNABORTED`) |

Summary: `accepted=3 rejected=2 closed=3 completed=1`, no accept/poll/close errors. The existing occupied connection completed normally.

Comparison:

- **Immediate close (current):** O(1) bounded, no extra handles/buffers, no slow-client occupancy, explicit `rejected_connections` metric. Cost: no HTTP status and unread request bytes can cause a client reset, so clients cannot rely on a `503` or clean EOF.
- **Bounded pending admission:** requires extra accepted-socket handles/state and a queue timeout; slow clients can occupy admission capacity and complicate exactly-once accounting. Not recommended as a default.
- **HTTP 503:** requires reading/parsing or at least bounded drain before a reliable response; unread bytes can trigger Windows reset and a slow or malicious client can consume rejection capacity. Safe delivery is not guaranteed under the current boundary. Not recommended without a separate drain/response policy.
- **Explicit metrics:** keep `rejected_connections` and `closed_connections`; optionally add rate-limited reason logging later, without changing the accept path.

Recommended overload policy: keep immediate accept-and-close with explicit rejection accounting and documented reset/EOF behavior. Revisit bounded admission or `503` only if a product requirement defines client-visible retry behavior and a bounded drain/response budget.

### Shutdown behavior

`event_loop_shutdown.ps1` started an idle connection, a partial request, and two partial slow-reader responses on full capacity (`capacity=4`, request/response timeouts `5000 ms`), then triggered loop shutdown through the bounded `max_runtime=2000 ms` control. Result: `accepted=4 closed=4 completed=0 rejected=0`, all deadline/error counters `0`, `partial_response_sends=12`, `send_blocked_events=8`, server shutdown elapsed `2016.380 ms`, active connections `0`. Idle and partial-request clients observed closure at about `1959 ms` and `1916 ms`; slow readers retained `6144` partial bytes each and drained client-side buffers after server close.

Every accepted socket had one event-loop owner, closed through the single guarded cleanup path, and no slot state remained after shutdown. Shutdown was bounded by the loop control and did not wait for client drain.

Signal-driven shutdown is still unavailable. Required future integration: a host/program stop request must signal a native Windows control event or equivalent without calling Goose from a signal/console handler; the event loop must observe it on each bounded poll tick (or wake a waitable event), stop accepting, choose an explicit close-or-bounded-drain policy for active slots, close every slot exactly once, close the listener, then run `event_cleanup`. This needs a separate transport/API design decision.

### Milestone 11 architecture decision

**Decision: 3 — Remain experimental. Not ready for production integration.**

Production integration is blocked by: synchronous handler head-of-line blocking and unenforceable handler budgets; no signal-driven graceful shutdown; overload behavior is immediate close without a safe HTTP rejection response; no two-machine/LAN validation; only a ~27-second soak; test-only socket tuning needed to stress partial responses at the 16 KB cap; and unresolved production defaults/policies for capacity, deadlines, handler ownership, and state sharing. The architecture remains a useful feasibility prototype, but Feather should keep the sequential server as the only supported server until those prerequisites receive separate approval and implementation. See section 14 of `docs/concurrency-design.md`.
