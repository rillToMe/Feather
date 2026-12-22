# Feather Product Requirements Document

Document status: current verified repository baseline. This document describes product intent, implemented behavior, limits, and roadmap boundaries. Detailed API signatures and error tables live in `docs/public-api.md`; architecture and transport internals live in `docs/architecture.md` and `docs/tcp-transport.md`.

Status labels used in this document:

- **Implemented**: present in source and covered by checked-in tests.
- **Experimental**: implemented but intentionally lower-level/unstable for applications.
- **Partial**: implemented only within a stated bound.
- **Planned**: committed for future delivery in repository documentation.
- **Not supported**: absent by design; requires an explicit architectural decision to add.

## 1. Product overview

Feather is an experimental, sequential HTTP/1.1 framework written primarily in Goose with a small C backend limited to Windows Winsock2 socket operations. It provides HTTP primitives, header validation, request parsing, request/response serialization, deterministic routing, enum-based middleware, configurable server limits, request-read deadlines, and a single-connection server.

The package uses one Goose entry point (`src/feather.goose`), one native build sidecar (`src/feather.build`), and no external package dependencies. It is verified only with Goose v2026.6 and Clang 23.1.8 targeting `x86_64-w64-windows-gnu` (MSYS2 CLANG64) on Windows loopback.

Feather is a foundation for small tools, examples, and further controlled development. It is not a production public-internet server and does not claim full HTTP/1.1 coverage.

## 2. Problem statement

Goose programs need HTTP capabilities without hiding core protocol behavior in an opaque external runtime. Moving HTTP logic into C would expand a memory-unsafe surface and make routing, framing, middleware, and error policy harder to test and evolve. Conversely, native Winsock access is required for sockets and cannot be written in Goose alone.

Feather resolves this by keeping all application-facing HTTP logic in Goose and confining C to a narrow, auditable socket adapter. The design must also prevent common failure modes: request smuggling ambiguities, response splitting, silent truncation, slow or silent clients holding a connection indefinitely, leaked sockets, use-after-close, and undocumented platform claims.

## 3. Product vision

A small, auditable HTTP/1.1 framework where:

- HTTP semantics and policy live in Goose and are easy to inspect and test.
- Native code remains a minimal, deterministic Winsock transport layer.
- Every limit, timeout, ownership rule, and failure mode is explicit.
- Routing and middleware are deterministic and fit Goose's verified compile-time capabilities.
- Every capability claim is backed by source, tests, or clearly labeled limitations.

Growth beyond this baseline must be deliberate. Concurrency, connection reuse, encryption, protocol extensions, and additional platforms change the architecture and cannot be added implicitly.

## 4. Goals

- Keep HTTP primitives, parsing, serialization, routing, middleware, and server decisions in Goose.
- Reject malformed, ambiguous, oversized, or injection-bearing input before it reaches a handler or output buffer.
- Provide deterministic route matching and an explicit middleware lifecycle without runtime function pointers or extension dependencies.
- Make resource ownership and cleanup predictable: bounded buffers, bounded request reception, bounded best-effort drain, and exactly-one close per accepted connection.
- Make configuration and failures observable through typed errors and preserved transport diagnostics.
- Preserve existing public behavior where possible and classify experimental/internal declarations honestly.
- Keep the C backend minimal, dependency-free, and directly testable.
- Document actual verified behavior and unverified edges without marketing claims.

## 5. Non-goals

The current product baseline does not aim to provide:

- Concurrency, worker threads, an async runtime, or a thread pool.
- Keep-alive, connection reuse, or pipelined request handling.
- TLS or public-internet security hardening.
- HTTP/2.
- POSIX or non-Windows transport support.
- Third-party runtime, library, or package-manager dependencies.
- Full RFC-complete HTTP/1.1 behavior beyond the documented subset.
- Chunked transfer encoding, automatic JSON/form body parsing, a response parser, or full URI/Host syntax validation.
- Database, authentication, sessions, templates, or production REST persistence.
- Aggregate execution deadlines covering handler/middleware runtime, serialization, aggregate send time, drain, or close.
- Blocking `accept` timeouts or signal-driven graceful OS shutdown.

Adding any excluded architecture-changing capability requires explicit requirements, design review, tests, and documentation updates.

## 6. Target users

- **Goose application developers** building small sequential HTTP services, local tools, demos, or tests who want HTTP logic expressed in Goose.
- **Framework contributors** extending primitives, routing, middleware, server behavior, or transport within the stated architecture.
- **Educators and language researchers** evaluating Goose's FFI, ownership rules, limited arrays, enums, and compile-time generic function values through a real systems project.
- **Local/loopback integrations** where one request per connection is acceptable and an external reverse proxy handles concurrency, TLS, or internet exposure if ever needed.

Feather is not positioned for direct untrusted-network deployment: it has no TLS, concurrency isolation, or production-grade connection scheduling.

## 7. Design principles

1. **Goose owns HTTP; C moves bytes.** Parsing, validation, serialization, routing, middleware, policy, configuration, deadlines, and cleanup decisions belong in Goose. C handles only Winsock lifecycle and socket I/O.
2. **Safety before mutation.** Validate configuration, headers, lengths, capacities, and framing before mutating state or emitting output. Failures leave outputs unchanged where documented.
3. **Explicit limits and errors.** Use typed enums for domain errors, negative validation codes for server/config failures, and preserved Winsock codes for transport diagnostics. Never silently truncate or ignore a failure.
4. **Bounded failure.** One total absolute deadline covers request reception; buffers and drains have fixed ceilings; timed-out sockets are closed rather than retried.
5. **Deterministic behavior.** Static-over-parameter routing is registration-order independent; middleware order and HEAD/OPTIONS defaults are fixed; the server serves one connection at a time.
6. **Verified Goose-native design.** Use only compiler-verified Goose constructs. Represent runtime-stored handlers/middleware as enum tags dispatched through compile-time generic function values.
7. **Additive compatibility.** Keep supported compatibility wrappers and stable entry points unless a breaking change is explicitly approved.
8. **Evidence-based documentation.** Distinguish implemented, experimental, partial, planned, and unsupported behavior; never turn unverified platform assumptions into guarantees.

## 8. Functional requirements

| ID | Requirement | Current status |
| --- | --- | --- |
| FR-01 | Represent HTTP methods, versions, requests, responses, status categories, and validated headers. Header lookup/removal is ASCII case-insensitive; empty values are distinct from missing headers; `set_header` replaces matching names. | **Implemented** (`src/http.goose`, `tests/http_primitives_test.goose`). |
| FR-02 | Serialize requests and responses into caller-provided limited byte buffers with computed `Content-Length`, HEAD/bodyless rules, CRLF output, validation before writing, and no partial output on failure. Provide legacy `bool` overloads and checked error overloads. | **Implemented** (`serialize_*` and `serialize_*_checked`; serialization tests). |
| FR-03 | Parse one HTTP/1.0 or HTTP/1.1 request from a byte slice with strict CRLF/header/Host/Content-Length validation, explicit incomplete/error results, exact consumed count, and no destination mutation on failure/incomplete input. | **Implemented for `Content-Length` framing only**; chunked/other transfer codings are rejected. |
| FR-04 | Register and match static and parameterized routes deterministically: static segments outrank parameters, duplicate equivalent shapes are rejected, trailing slash is significant, `HEAD` falls back to `GET`, explicit routes override automatic `OPTIONS`, and framework 404/405/OPTIONS/500 behavior is defined. | **Implemented** (`src/router.goose`, `src/app.goose`). |
| FR-05 | Decode route parameters and parse query strings safely with bounded storage, ordered duplicate query keys, `+`-as-space for queries, malformed-escape reporting, and no effect of encoded separators on route segmentation. | **Implemented** (8 params/route, 32 query pairs max). |
| FR-06 | Support ordered middleware with Before/After phases, Stop/Error actions, response reset/serialization ordering, and replacement semantics for framework-generated responses. | **Implemented** using enum tags and compile-time dispatcher functions. |
| FR-07 | Validate and serve with configurable bind address, port, receive/send timeouts, total request-reading deadline, max request length, and max response length; reject invalid config before accept/use. | **Implemented** (`ServerConfig`, numeric IPv4 only). |
| FR-08 | Enforce one absolute monotonic request-reading deadline across request line, headers, and body; bound each receive by the smaller of the remaining total deadline and per-receive timeout; close timed-out/silent/incomplete/trickling connections without a response and continue serving later connections. | **Partial** — implemented for request reception; handler/middleware execution, serialization, send, drain, and close are outside the total deadline. |
| FR-09 | Enforce request/response limits and checked serialization: incomplete requests at the request buffer limit return `413`, oversized responses fail without truncation, invalid response headers fail, and serializer failures send zero bytes. | **Implemented**. |
| FR-10 | Provide low-level FFI transport operations for Winsock init/cleanup, numeric IPv4 listen, loopback connect, blocking accept, timeouts, monotonic clock, absolute-deadline receive, send loop, half-close, and close with opaque handles and preserved error codes. | **Experimental** transport API; implemented and tested. |
| FR-11 | Provide runnable examples covering HTTP primitives, serialization, TCP hello, routed middleware, and an in-memory REST CRUD API. | **Implemented** (`examples/`; REST storage is in-memory and tutorial-grade). |
| FR-12 | Validate behavior through assert-based Goose tests, strict C tests, and live loopback curl/PowerShell integration scripts. | **Implemented** (`tests/`; see verification scope below). |

### Current behavior contracts

- **Server lifecycle:** accepted connections receive configured socket timeouts and one total request deadline. For an already accepted connection, config validation or timeout-setup failure closes it once before reading; serve/listen wrappers reject invalid config before accepting. Every path after successful timeout setup reaches the cleanup helper exactly once: half-close send side, best-effort bounded drain only when unread bytes remain and shutdown/drain setup succeed, then close once.
- **Timeout/disconnect behavior:** request deadline expiry or receive timeout records `TCP_ERROR_TIMEOUT` (`10060`), sends no response, and closes. Disconnect before a complete request sends no response and records no error. There is no `408` response.
- **Parse errors:** parser failures map to `414`, `413`, `501`, `505`, or `400` as documented; an incomplete request filling `max_request_len` maps to `413`. Error responses are plain text with `Connection: close`.
- **Response failures:** checked serialization distinguishes `BufferTooSmall` from `InvalidHeader`; server maps them to `SERVER_ERROR_RESPONSE_TOO_LARGE` or `SERVER_ERROR_RESPONSE_INVALID`. Zero response bytes are sent. A transport send failure may leave a partial response on the wire.
- **Drain:** after an error/over-limit response with unread input, shutdown/drain is best-effort and bounded to 64 KiB, 8 reads, and a 100 ms per-read timeout. It improves `413` delivery but cannot guarantee it under large uploads or peer reset.
- **Serving errors:** `serve_*_once_config` validates config before accept and returns `false` only for invalid config or accept failure. Once a connection is accepted and handled, it returns `true` with the per-connection code in `out_error`. `listen_config` continues after per-connection errors and surfaces the first fatal startup/accept error while still closing/cleaning up.

## 9. Non-functional requirements

| ID | Requirement | Current status / constraint |
| --- | --- | --- |
| NFR-01 | Compatibility claims must match tested compiler/platform. | Verified only with Goose v2026.6, Clang 23.1.8 CLANG64, Windows Winsock2 on loopback. |
| NFR-02 | Resource usage must be bounded and predictable. | Fixed compile-time ceilings plus runtime configurable limits below those ceilings; C has no heap allocation; no concurrency or unbounded queue. |
| NFR-03 | Ownership and cleanup must be explicit and safe. | Opaque handles closed once; C retains no pointers; accepted connections always closed; repeated Winsock init/cleanup supported and tested; serializer restores output length on failure. |
| NFR-04 | Input validation must prevent framing ambiguity and response splitting. | Strict parser/header/serializer validation; conflicting framing, transfer encoding, obs-fold, invalid bytes, and CR/LF injection are rejected before use/output. |
| NFR-05 | Behavior must be deterministic for a sequential server. | Routing precedence is order-independent for static vs parameter segments; middleware order and framework responses are fixed; one request per connection is handled sequentially. |
| NFR-06 | Slow or disconnected clients must not hold request reception indefinitely. | Absolute monotonic request deadline default 5000 ms plus optional per-receive timeout; timeout/disconnect closes without response and does not stop later connections. |
| NFR-07 | Public API changes must preserve compatibility unless explicitly breaking. | `struct` default preserves omitted `request_timeout_ms`; legacy serializers and `listen` remain supported; additions are documented/classified. |
| NFR-08 | Code must stay testable with no external dependencies. | Goose assert suites, standalone C test under `-Wall -Wextra -Werror`, PowerShell/native-socket integration, curl integration; only Windows system socket library `ws2_32`. |
| NFR-09 | Documentation must state verified guarantees and unverified edges. | README/docs/PRD separate verified behavior from unverified platform/network conditions and absent features. |
| NFR-10 | Performance must not be claimed without measurement. | Measured by Milestone 18 benchmark/stress suites on same-host Windows loopback (`docs/benchmarking.md`, `docs/stress-testing.md`, `docs/performance-analysis.md`); raw evidence in `benchmarks/results/20261222-full/`. Sequential blocking design; no throughput/latency SLA is established. Official server sweeps were client-process limited, so server capacity is not established; the 1,000,000-request stress target recorded 2 failures/timeouts. |

## 10. Architecture overview

```text
Application program (Goose)
        |
        v
src/app.goose       dispatch, middleware lifecycle, routed server loop
  |         |
  v         v
src/router   src/server.goose   ServerConfig, receive/parse/serialize/send, cleanup, hello server
                |
                v
             src/http.goose      HTTP model, headers, parser, serializers
                |
                v
             src/tcp.goose       FFI declarations and transport error codes
                |
                v
      src/tcp_transport.c/.h     Winsock socket operations only
```

`src/feather.goose` imports all modules and is the single package entry point. `src/feather.build` supplies `tcp_transport.c` and `ws2_32` to Goose builds.

Request flow for one connection:

1. `listen_config` validates config, parses numeric IPv4, initializes Winsock, binds/listens, and loops `serve_routed_once_config`.
2. `serve_routed_once_config` validates config, accepts one connection, and delegates to `handle_routed_connection_config`.
3. `handle_http_connection_config_with` validates config, applies socket timeouts, starts one absolute request deadline, and receives/parses chunks into a runtime-sized request buffer until complete, error, limit, timeout, or disconnect.
4. On a complete request, the route dispatcher/middleware runs and produces a response; checked serialization writes into a response buffer bounded by `max_response_len`; `tcp_send` sends it.
5. Cleanup half-closes send, optionally drains within fixed bounds, and closes the connection once. The loop accepts the next connection only afterward.

All requests are processed one at a time. No response parsing, keep-alive, pipeline queue, or concurrent client handling exists.

## 11. API design principles

- **Single entry point:** applications import `feather` from `src/`; internal modules are not separate public packages.
- **Documented classification:** Goose lacks privacy/re-export controls, so `docs/public-api.md` classifies declarations as stable public, experimental (low-level transport, hello helpers), or internal implementation details.
- **Typed domain outcomes:** configuration, parser, header, serializer, router, and middleware APIs use specific enums or result structs; transport diagnostics are preserved as `i64` error codes.
- **Compatibility wrappers:** legacy `bool` serializers and `listen(port, ...)` remain supported; checked serializers and `listen_config` expose failure causes.
- **Additive configuration:** `ServerConfig.request_timeout_ms` has a default so named struct literals omitting it remain valid.
- **Goose-compatible dispatch:** stored handlers/middleware are enum tags; compile-time generic dispatcher function values supply behavior. This is intentional, not a missing dynamic callback feature.
- **Explicit ownership:** slices passed to C are borrowed for the call only; handles are caller-owned opaque tokens; returned slices are borrowed from their container owner.

## 12. Security and reliability requirements

- **Trust-boundary validation:** validate config, headers, parser input, lengths, and buffer capacity before acting. Invalid headers must never reach output; invalid requests must never invoke routes or handlers.
- **Strict request framing:** accept only `Content-Length` framing. Reject all `Transfer-Encoding` headers, any `Content-Length` + `Transfer-Encoding` combination, and conflicting `Content-Length` values; validate decimal content length with an overflow guard; require one non-empty `Host` for HTTP/1.1; and reject bare CR/LF and obs-fold continuations.
- **No response splitting or silent truncation:** header names/values are validated before serialization; serializers check capacity before every write and restore output length on failure. Server-side serialization errors send zero bytes.
- **Slow-client defense:** use one absolute monotonic deadline independent of receive progress; each receive wait is additionally bounded by a fresh per-receive timeout when enabled. Timed-out sockets close immediately because Winsock state after timeout is indeterminate. No response is attempted after a failed read or timeout.
- **Bounded resources:** request/response limits are capped at compile-time ceilings (16384 bytes each), body at 8192, request target at 2048, header storage by request buffer budget, route params at 8, query pairs at 32, middleware at 16, and drain at 64 KiB / 8 reads / 100 ms per read. C allocates no heap memory.
- **Loopback-safe default/network exposure:** default bind is `127.0.0.1`; listener uses `SO_EXCLUSIVEADDRUSE` to prevent competing binds. Non-loopback binding is an explicit numeric IPv4 configuration choice and has no TLS, authentication, or DoS protection for untrusted networks.
- **Cleanup guarantees:** all accepted-connection paths close once; config/timeout-setup failures close once; shutdown/drain errors do not mask earlier errors; close error is recorded only when no earlier error exists; listener and Winsock cleanup follow handle closure.
- **Explicit unverified edges:** do not claim POSIX/other Winsock compatibility, non-loopback network fault behavior (loss/reordering/NAT), accept timeout or signal shutdown, aggregate handler/send deadlines, or deterministic server-path `WSAEINTR`/mid-write failure injection. Failed-send/partial-send/peer-reset paths are covered directly in C tests.

## 13. Current feature inventory

| Capability | Status | Notes |
| --- | --- | --- |
| HTTP methods, versions, requests/responses, status class checks, response builder | **Implemented** | Public API in `src/http.goose`. |
| Header validation, case-insensitive lookup/removal, replace-by-set | **Implemented** | Empty values valid and distinct from missing. |
| Request/response serialization with Content-Length and HEAD/bodyless handling | **Implemented** | Both legacy `bool` and checked error variants. |
| HTTP/1.1/1.0 request parser | **Implemented (subset)** | Content-Length framing only; strict line/header/Host checks. |
| Response parser/deserializer | **Not supported** | No implementation or tests. |
| Chunked/other transfer encodings | **Not supported** | Explicitly rejected as unsupported/conflicting framing. |
| Deterministic router and query parser | **Implemented** | 7 registerable methods; static/param patterns; max 8 params, 32 query pairs. |
| Middleware Before/After lifecycle | **Implemented** | Enum tags plus dispatchers; no runtime `next()` function values. |
| `ServerConfig` validation and configurable limits/timeouts/deadline | **Implemented** | Numeric IPv4 bind only; 7 fields; defaults 127.0.0.1:8080, 5000 ms, 16384 bytes; checked `set_server_bind_address` and config/error message helpers. |
| Request/Response facade | **Implemented** | `feather::create`, borrowed Request accessors with caller-owned query scratch, checked Response mutation (`status`, `header`, `content_type`, `send`), and validated pre-serialized `json`; generic object JSON deferred. |
| External source generator and CLI | **Implemented** | Named handlers/middleware, all seven route methods, `listen`/`listen_config` transformation, source-located invalid/duplicate route diagnostics, staging/recovery, Goose v2026.6 gate. |
| Absolute request-read deadline and slow-client cleanup | **Implemented** | Bounds reception only; no aggregate handler/send deadline; no `408`; zero disables. |
| Aggregate request execution/send deadline | **Not supported** | Handler/middleware runtime, serialization, aggregate send, drain, and close are not bounded by the request deadline. |
| Response size/invalid-header serialization failure handling | **Implemented** | Zero bytes sent on serializer failure. |
| Best-effort post-response/error drain | **Implemented (bounded)** | 64 KiB / 8 reads / 100 ms read timeout; not a delivery guarantee under reset/large uploads. |
| Windows Winsock2 transport | **Implemented / Experimental API** | Explicit init/cleanup, IPv4 listen/accept, loopback connect, timers, send/recv/shutdown/close. |
| Benchmark and stress infrastructure | **Implemented** | Isolated `benchmarks/` harness: microbenchmarks, production server concurrency/baselines/memory, experimental event-loop suite, connection waves, protocol probes, volume stress, and soak; machine-readable results and analysis in `docs/benchmarking.md`, `docs/stress-testing.md`, `docs/performance-analysis.md`. |
| Loopback server examples and REST CRUD example | **Implemented** | In-memory tutorial data; not production persistence/auth. |
| Concurrency, async runtime, thread pool | **Not supported** | Sequential single connection only. |
| Keep-alive / pipelining | **Not supported** | One request per connection; extra bytes drain best-effort only. |
| TLS | **Not supported** | No encryption or certificate handling. |
| HTTP/2 | **Not supported** | HTTP/1.x text wire format only. |
| POSIX / non-Windows backend | **Not supported** | C includes Winsock/Windows headers only. |
| Accept timeout / signal-driven graceful shutdown | **Not supported** | Blocking accept; no handling of OS shutdown signals. |
| DNS, hostnames, IPv6 | **Not supported** | Canonical numeric IPv4 only. |
| Automatic JSON or form body parser | **Not supported** | `res.json(value)` validates and sends pre-serialized JSON text only; no reflective object serializer. REST example manually parses URL-encoded form bodies via existing query parser. |

## 14. Known limitations

- The total request deadline covers request reception only. Handler/middleware runtime, serialization, aggregate response-send duration, drain, and close are not covered; socket send timeout applies per send call.
- Deadline expiry/receive timeout sends no `408`; connection simply closes. Setting `request_timeout_ms = 0` disables the total deadline, setting `recv_timeout_ms = 0` disables the per-receive timeout, and both `0` leave blocking receive.
- `accept` blocks without timeout; no graceful signal shutdown exists. `listen`/`listen_config` loop until accept fails.
- Drain is best-effort. A client with more than the drain budget, continuing to send, or resetting can still receive a TCP reset instead of a complete `413`.
- Request/response ceilings cannot exceed 16384 bytes each; body is capped at 8192 and target at 2048. Header count is bounded indirectly by the total request buffer, not by a separate count limit.
- Parser checks Host presence/uniqueness/non-emptiness rather than full Host syntax, and checks target length/printability rather than full URI grammar. Identical duplicate `Content-Length` headers are accepted and preserved.
- Status codes are not range-validated; unmapped reason phrases serialize as `Unknown`. Request serialization does not add Host automatically; response serialization does not add Date/Server.
- `set_body` on a fixed-body destination can hit a limited-array runtime abort if the caller ignores `MAX_HTTP_BODY_LEN`; server parser and response serializer validate lengths to avoid this on their paths.
- Numeric IPv4 only; no DNS, IPv6, TLS, access control, or public-network hardening. `tcp_connect` is a blocking loopback test/client helper without configurable connect timeout.
- No dynamic route removal/introspection beyond public fields, no wildcard/catch-all/regex/optional route features, no trailing-slash normalization. Changing handler/middleware tags requires extending their enum and dispatcher.
- REST example data is global in-memory storage limited to 8 users and resets on process restart; it is not a production data layer.
- Verification is Windows loopback only with the listed compiler/runtime. Timing integration tests depend on host scheduling; non-loopback failures and deterministic server-path `WSAEINTR`/mid-write failure injection are unverified. C transport tests separately cover mock partial/failed send, real timeouts, and peer reset.
- Benchmark evidence exists only for the recorded same-host Windows loopback run (`benchmarks/results/20261222-full/`): Goose v2026.6, clang 23.1.8, i5-12450HX, Windows 11. It is not a production SLA or capacity guarantee. Official server sweeps were limited by the single loadgen process (client CPU frequently 92-98% of one core, server CPU never reached the 80% heuristic threshold), so Feather's server throughput ceiling was not established. The 1,000,000-request volume stress target recorded 2 failures (1 connection failure, 1 timeout) with 999,998 successful requests, and the 21,035.9 ms max-latency outlier's root cause is unconfirmed. Only the five-minute soak was run; 15/30/60-minute soak targets were skipped for session time budget. See `docs/performance-analysis.md` and `docs/stress-testing.md`.

## 15. Roadmap

### Delivered baseline

The repository history and tests support the following delivered stages:

1. HTTP primitives, validated headers, and response builder.
2. Request/response serialization with checked failures.
3. HTTP/1.1 request parser.
4. Windows Winsock TCP transport and hardening.
5. Deterministic router, query parsing, and middleware lifecycle.
6. Public API stabilization/classification and compatibility wrappers.
7. Server reliability hardening: configurable limits/timeouts, absolute request-read deadline, slow-client cleanup, serializer failure safety, bounded drain, and exactly-one close.
8. Reproducible benchmark and stress infrastructure (Milestone 18): parser/serializer/router/facade microbenchmarks, production server concurrency 1-256, fixed-response native/Goose baselines, isolated event-loop measurements, memory suite, connection/protocol stress, 10k-1M volume stress, and soak runner with raw evidence in `benchmarks/results/20261222-full/`.

These are completed baseline capabilities, not claims about future delivery.

### Planned

**No future features or dates are committed in repository documentation.** There is no checked-in roadmap schedule or release plan beyond the baseline above.

### Deferred candidates — not planned or authorized

The following have been identified as outside the current baseline. They are **not commitments** and require an explicit product/architecture decision, requirements, and tests before implementation:

- Concurrency, worker pools, or async runtime.
- Keep-alive and pipelining.
- TLS and public-network hardening.
- HTTP/2.
- POSIX or additional transport backends.
- Accept timeouts and signal-driven graceful shutdown.
- Aggregate handler/middleware/send deadlines or `408` timeout responses.
- HTTP response parsing/deserialization and chunked transfer encoding.
- IPv6/DNS and richer URI/Host validation.
- Production REST features (persistent storage, auth, JSON body parser).

Any scope-restricting or architecture-changing item from the Non-goals list requires explicit approval rather than incremental addition.

## 16. Acceptance criteria

### Current baseline acceptance

- All non-generator checked-in `.goose` files pass `goose check`; generator-based example sources pass `feather check` after generation.
- All seven Goose test suites pass: HTTP primitives, serialization, parser, TCP transport, router, API/config/deadline, and request/response facade tests.
- All nine non-server raw examples run; raw server examples (`tcp_hello_server`, `routed_server`, `facade_server`) build with the verified CLANG64 compiler.
- Generator-based examples (`simple_server`, `request_response`, `server_config`, `rest_api`) pass `feather check` and `feather build`; the server examples pass their curl integration scripts.
- The C transport test compiles and passes with `-std=c11 -O2 -Wall -Wextra -Werror` and `-lws2_32`.
- Router curl, REST curl, facade curl, DX example curl, and server reliability integration scripts pass on their documented ports.
- Verified guarantees in this PRD match `docs/public-api.md`, `docs/architecture.md`, `docs/tcp-transport.md`, and `README.md`.
- Unverified platform/network conditions and limitations are stated explicitly; no planned or unsupported item is described as existing.
- `AGENTS.md`, `PRD.md`, README, and architecture/API/transport docs agree on entry point, toolchain, defaults, limits, deadline scope, cleanup behavior, and scope restrictions.

### Acceptance for future changes

- The change has explicit scope approval if it crosses any scope restriction.
- Behavior and failure paths have tests; C changes pass strict compilation flags when applicable.
- Public/experimental/internal API classification and relevant docs are updated.
- Compatibility is preserved unless a breaking change is explicitly approved.
- The complete validation matrix passes, generated artifacts are removed, and the result report states actual results and remaining unverified behavior.
