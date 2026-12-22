# Feather Architecture

## Scope

Feather is a sequential, single-connection HTTP/1.1 framework written primarily in Goose with a small C Winsock transport. It intentionally has no concurrency, keep-alive, pipelining, TLS, HTTP/2, POSIX backend, async runtime, or thread pool. A request deadline bounds the complete request-reading process, and each response closes its connection.

Verified toolchain for the current server hardening baseline:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
```

## Module layers

```text
application program
        |
        v
src/facade.goose ------------- Request/Response facade, feather::create
  |                                 |
  | wraps                           | wraps
  v                                 v
src/app.goose  ---------------- dispatch_request, middleware lifecycle, routed server loop
  |        |                         |
  v        v                         v
src/router.goose             src/server.goose ---------------- ServerConfig, connection lifecycle, hello server
                                   |
                                   v
                             src/http.goose ---------------- HTTP types, headers, parser, serializer
                                   |
                                   v
                             src/tcp.goose ---------------- extern bindings and error codes
                                   |
                                   v
                         src/tcp_transport.c/.h -------- Winsock socket operations only
```

`src/feather.goose` is the single package entry point. It imports `http`, `router`, `tcp`, `server`, `app`, and `facade`. Goose modules have no privacy, export list, or re-export mechanism; imported declarations are visible to the program. The package keeps public declarations stable and marks lower-level transport helpers as experimental in `docs/public-api.md`. Facade declarations are in namespace `feather`; underlying modules remain unqualified.

## Goose import and namespace findings

Compiler probes with Goose v2026.6 confirmed:

- A package entry imports its modules; declarations in those modules are visible unqualified when the files declare no namespace.
- `namespace name;` puts declarations in a namespace; users must write `name::symbol`.
- `namespace alias = target;` is file-local and does not leak to importing files.
- There is no re-export or visibility keyword. Namespacing internal modules would not make them private, only make callers qualify them. Renaming/namespace-breaking every existing symbol would add churn without hiding internals.
- Function values are compile-time generic arguments. They cannot be stored in structs, arrays, variables, or returned.

## Dispatch and middleware lifecycle

Route and middleware tags are plain enum values stored in fixed arrays or a resizable route array. The application supplies two compile-time function values:

```goose
HandlerF(handler, request, params, response) -> HandlerResult
MiddlewareF(middleware, phase, request, response) -> MiddlewareAction
```

`dispatch_request` performs:

1. Reset response status to `200`, clear headers/body, set `Connection: close`.
2. Run `Before` middleware in registration order. Track how many entered.
3. On `Stop`, skip routing/handler and keep current response.
4. On `Error`, replace response with `500 Internal Server Error` and skip routing.
5. Otherwise match route and either invoke handler, emit automatic `OPTIONS`, emit `405` with `Allow`, or emit `404`.
6. Run `After` middleware in reverse order for every middleware whose `Before` phase entered. `After` sees framework responses too; `After` `Error` replaces with `500` and halts further After middleware.
7. Serialization happens after dispatch; middleware cannot mutate bytes already sent.

Framework-generated `404`, `405`, automatic `OPTIONS`, and `500` responses replace earlier Before response changes. Early `Stop` responses and normal handler responses preserve them. This choice is documented and tested in `tests/router_test.goose` and `tests/router_curl_integration.ps1`.

## Public facade and dispatcher integration

`src/facade.goose` provides the additive `feather` namespace facade without replacing the router, HTTP model, middleware, or serializer:

- `feather::create<H, M>()` calls `new_router<H, M>()`; there is no parallel router implementation.
- `Request` holds borrowed references to the raw `HttpRequest` and matched `RouteParams`. Its UFCS accessors wrap existing method/path/param/header/body lookup and the existing query parser using a caller-owned `QueryParams` scratch (avoiding ~128 KiB inline storage in every request).
- `Response` owns an `HttpResponse` by value because a mutable reference-holding response facade can fail Goose borrow checking when header storage may resize. The dispatcher calls `wrap_response`, invokes the handler, and calls `commit_response` after success; the commit copies a local snapshot back to the raw response.
- Response methods delegate to existing `set_header` validation/replacement and the new checked `set_body_checked`; `json` validates one pre-serialized JSON value with the Goose standard library `json` reader before atomically replacing `Content-Type` and the body. Configured `max_response_len` remains enforced by the existing checked serializer during server send.
- Handler/middleware tags and dispatcher function values remain required. Middleware continues to use the raw dispatch signature and lifecycle.

The full flow is: `dispatch_request` reset/middleware/routing -> handler dispatcher constructs `Request` and `Response` facades -> named handler mutates facade -> `commit_response` writes raw `HttpResponse` -> existing middleware After and serializer/server send continue unchanged. See `docs/request-response.md`.

## Build-time source generator

`tools/feather-generator/` is an external PowerShell 7 tool, not part of the runtime architecture. `feather generate app.goose` scans a restricted source subset, writes a separate transformed root and `<stem>_generated/dispatchers.goose`, and emits deterministic handler/middleware enums plus dispatchers using the facade flow above. The generated root imports the generated module; the original source is untouched. Goose does not invoke the tool, so compilation remains `goose build <generated-root>`. Generator discovery validates literal route paths and duplicate route shapes against the same rules as the runtime router and injects generated dispatchers for direct `app.listen` and `app.listen_config` calls with source-located diagnostics.

`tools/feather-cli/` is a thin PowerShell 7 orchestrator over that generator and the external Goose compiler. `feather check`, `feather build`, and `feather run` stage generated files uniquely, preserve `.build` sidecar relative paths by using isolated workspaces or same-directory unique fallback names, invoke Goose with `ArgumentList` boundaries, check Goose v2026.6 via `goose version`, propagate exit codes, and clean staging. Staging uses owner metadata (mode, token, PID, process start ticks) with owner metadata removed last on cleanup; interrupted runs are recovered by scanning for dead owned workspaces without touching active workspaces or unrelated files. It is not a runtime dependency. See `docs/cli.md` and `docs/production-readiness.md`.

## Routing pipeline

`match_route` strips the query portion only for path matching, computes specificity by comparing static versus parameter segments left to right, then inspects routes with the equivalent winning pattern shape. Static wins over parameter regardless of registration order. Duplicate registration rejects equivalent shapes for the same method at registration time. Route parameter values are decoded once from captured segments; decoded separators are rejected so they cannot change segment boundaries. Query parsing is a separate API (`parse_query`) and never affects route matching.

## Server and transport lifecycle

`src/server.goose` owns:

- `ServerConfig` defaults and validation, including the total request deadline.
- Runtime-sized bounded request buffer and response serialization buffer.
- Request receive/parse loop, per-connection socket timeout application, and absolute request deadline checks.
- Parse-error to HTTP status mapping (`400`, `413`, `414`, `501`, `505`).
- Serialization failure mapping (`-5` too large, `-7` invalid response header).
- Bounded best-effort drain, send-side shutdown, and exactly-one close.
- Hello response helper and default wrappers.

`src/app.goose` layers routing over the same connection lifecycle in `handle_http_connection_config_with`. `listen_config` validates configuration, parses numeric IPv4 bind address, initializes Winsock, listens, loops on `serve_routed_once_config`, then closes listener and cleans Winsock. `listen(port, ...)` is a compatibility convenience wrapper using default config.

`ServerConfig` can configure bind address, port, receive/send timeouts, total request deadline, max request size, and max response size. All seven settings are honored by the server path:

- Bind address is parsed as canonical numeric IPv4 and passed to C as host-order `u32`; C converts to network order for `bind`.
- Port, timeouts, deadline, and limits are validated by Goose before any socket work. Negative timeout or deadline values are rejected; zero disables the corresponding timeout or deadline.
- Request buffer uses Goose runtime limited array `u8[..] = [..max_request_len]`.
- Response buffer uses runtime capacity and `serialize_response_checked`, so small limits return `SERVER_ERROR_RESPONSE_TOO_LARGE` rather than truncating.
- Per-operation timeouts are set on accepted connections via Winsock `SO_RCVTIMEO`/`SO_SNDTIMEO`. No accept timeout exists.

### Request deadline and cleanup

`handle_http_connection_config_with` validates the config, applies per-operation socket timeouts, then starts one absolute monotonic request deadline (`tcp_now_ms()` uses `GetTickCount64`) when `config.request_timeout_ms > 0`. Invalid config or timeout-setup failure closes the accepted connection once and returns before the receive loop. The deadline covers only request reception: request line, headers, and body across all receives up to parse completion, limit detection, timeout, or disconnect. It does not cover waiting in `accept`, handler or middleware execution, response serialization, send, drain, or close.

Each receive waits at most until the earlier of the request deadline and a fresh per-receive deadline `now + config.recv_timeout_ms` (when receive timeout is enabled). `tcp_recv_until` performs the bounded wait with Winsock `select` and then `recv`, so progress on an incomplete request does not reset the total deadline. When the absolute deadline expires, receive returns `-1` with `WSAETIMEDOUT` (`TCP_ERROR_TIMEOUT == 10060`), even if data is already buffered.

Every path after config validation and timeout setup reaches `finish_http_connection` exactly once. It calls `tcp_shutdown_send`. If unread request bytes remain (`needs_drain`), shutdown succeeded, and setting the drain timeout (`SERVER_DRAIN_TIMEOUT_MS`, 100 ms) succeeded, it drains at most `MAX_HTTP_DRAIN_LEN` (64 KiB) or `MAX_HTTP_DRAIN_READS` (8) reads. It then closes the connection exactly once. Shutdown and drain-setup errors are not surfaced, preserving earlier `out_error` semantics; a close error is stored only when no earlier error exists. Timeout and early-disconnect paths never attempt a response. Parse-error, over-limit, and extra-byte paths use drain before close after sending their response.

C code remains limited to socket lifecycle and data movement. It has no HTTP parsing, routing, middleware, or allocations.

## State and ownership

- Handler and middleware behavior lives in enums plus dispatcher functions. Dispatcher functions may be nested inside `main` to capture application state, or handlers may use globals/data passed in request/response/state. Stored tags have no closure environment.
- Route patterns are copied into owned `u8[]` at registration.
- Request header records own copied `u8[]` names/values; response/body/target use fixed limited arrays for predictable inline storage.
- `Request` facade fields borrow the raw request/params and must not outlive them; query results borrow caller-owned scratch. `Response` facade fields own a copy of the raw response and are committed with a snapshot copy.
- `get_route_param`, `get_header`, and request facade accessors return borrowed slices rooted in their containing value; copy into owned storage if retained beyond the owning value's life.
- C never retains Goose slices or pointers after a call returns.

## Error propagation

- Parser returns specific `ParseError`; server converts parser errors to HTTP statuses before routing.
- Header validation uses `HttpHeaderError` and preserves the response on invalid mutation.
- Serializers have compatibility `bool` wrappers and checked `SerializeError` variants; server uses checked variants to distinguish invalid headers from buffer limits.
- Router registration returns `RouterError`; match returns a status and computed `Allow`; dispatch returns `RouteOutcome`.
- TCP uses `i64` output codes preserving Winsock values plus negative validation constants.
- Server startup via `listen_config` exposes config codes and preserves transport init/listen/accept/close/cleanup errors; negative `request_timeout_ms` returns `SERVER_ERROR_INVALID_REQUEST_TIMEOUT` (`-13`). Legacy `listen` only exposes `bool`.
- Request deadline expiry or receive timeout sets `out_error` to `TCP_ERROR_TIMEOUT` (`10060`), sends no response, and closes the connection once. `serve_*_once_config` still returns `true` because the connection was accepted and closed; `listen_config` continues serving later connections. Handler/middleware and response send are not bounded by the request deadline.
- `listen` loops across per-connection errors by design; use `serve_routed_once_config` or `serve_http_once_config` when the caller needs per-connection error codes.

## Security and resource limits

- Loopback default bind; configurable numeric IPv4 is explicit.
- `SO_EXCLUSIVEADDRUSE` prevents competing binds on Windows.
- One absolute request deadline (`request_timeout_ms`, default 5000 ms) covers request line, headers, and body across all receives; progress does not extend it. Effective receive wait is also bounded by `recv_timeout_ms` when non-zero. Setting either timeout to `0` disables that bound; setting both to `0` makes receive blocking.
- Fixed stack ceilings for request/response (`16384` bytes), body (`8192`), target (`2048`), route params (`8`), query params (`32`), middleware (`16`). Header count and each header's size are bounded indirectly by the total request buffer limit.
- Parser rejects ambiguous framing, invalid headers, malformed line endings, and oversized requests before response generation.
- Serializer validates headers before writing and leaves output unchanged on failure.
- No dynamic C allocation; handles are opaque nonzero tokens closed once.

## Verified behavior and unverified edges

Tests cover deadline expiry for silent, incomplete request-line, incomplete-header, incomplete-body, trickling, and disconnecting clients; recovery of the next request; exact and over-limit request/response boundaries; header count/size behavior within the request budget; serializer failures with zero response bytes; shutdown/drain/close cleanup; and repeated Winsock init/cleanup. Only the listed Goose version, CLANG64 compiler, and Windows Winsock2 on loopback are tested.

Unverified or absent: POSIX and other Winsock versions; accept timeouts and signal-driven shutdown; total handler/middleware runtime or aggregate response-send duration (only per-call socket send timeouts apply); deterministic OS injection of `WSAEINTR` or mid-write network failure on the server path (failed-send and peer-reset paths are covered by C transport tests).
