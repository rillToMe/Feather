# Feather Architecture

## Scope

Feather is a sequential, single-connection HTTP/1.1 framework written primarily in Goose with a small C Winsock transport. It intentionally has no concurrency, keep-alive, pipelining, TLS, HTTP/2, POSIX backend, async runtime, or thread pool.

Verified toolchain for Milestone 6:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
```

## Module layers

```text
application program
        |
        v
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

`src/feather.goose` is the single package entry point. It imports `http`, `router`, `tcp`, `server`, and `app`. Goose modules have no privacy, export list, or re-export mechanism; imported declarations are visible to the program. The package keeps public declarations stable and marks lower-level transport helpers as experimental in `docs/public-api.md`.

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

## Routing pipeline

`match_route` strips the query portion only for path matching, computes specificity by comparing static versus parameter segments left to right, then inspects routes with the equivalent winning pattern shape. Static wins over parameter regardless of registration order. Duplicate registration rejects equivalent shapes for the same method at registration time. Route parameter values are decoded once from captured segments; decoded separators are rejected so they cannot change segment boundaries. Query parsing is a separate API (`parse_query`) and never affects route matching.

## Server and transport lifecycle

`src/server.goose` owns:

- `ServerConfig` defaults and validation.
- Runtime-sized bounded request buffer and response serialization buffer.
- Request receive/parse loop and per-connection timeout application.
- Parse-error to HTTP status mapping (`400`, `413`, `414`, `501`, `505`).
- Serialization failure mapping (`-5` too large, `-7` invalid response header).
- Bounded best-effort drain, send-side shutdown, and exactly-one close.
- Hello response helper and default wrappers.

`src/app.goose` layers routing over the same connection lifecycle in `handle_http_connection_config_with`. `listen_config` validates configuration, parses numeric IPv4 bind address, initializes Winsock, listens, loops on `serve_routed_once_config`, then closes listener and cleans Winsock. `listen(port, ...)` is a compatibility convenience wrapper using default config.

`ServerConfig` can configure bind address, port, receive/send timeout, max request size, and max response size. All six settings are honored by the server path:

- Bind address is parsed as canonical numeric IPv4 and passed to C as host-order `u32`; C converts to network order for `bind`.
- Port, timeout, and limits are validated by Goose before any socket work.
- Request buffer uses Goose runtime limited array `u8[..] = [..max_request_len]`.
- Response buffer uses runtime capacity and `serialize_response_checked`, so small limits return `SERVER_ERROR_RESPONSE_TOO_LARGE` rather than truncating.
- Timeouts are set on accepted connections via Winsock. No accept timeout exists.

C code remains limited to socket lifecycle and data movement. It has no HTTP parsing, routing, middleware, or allocations.

## State and ownership

- Handler and middleware behavior lives in enums plus dispatcher functions. Dispatcher functions may be nested inside `main` to capture application state, or handlers may use globals/data passed in request/response/state. Stored tags have no closure environment.
- Route patterns are copied into owned `u8[]` at registration.
- Request header records own copied `u8[]` names/values; response/body/target use fixed limited arrays for predictable inline storage.
- `get_route_param` and `get_header` return borrowed slices rooted in their containing value; copy into owned storage if retained beyond the owning value's life.
- C never retains Goose slices or pointers after a call returns.

## Error propagation

- Parser returns specific `ParseError`; server converts parser errors to HTTP statuses before routing.
- Header validation uses `HttpHeaderError` and preserves the response on invalid mutation.
- Serializers have compatibility `bool` wrappers and checked `SerializeError` variants; server uses checked variants to distinguish invalid headers from buffer limits.
- Router registration returns `RouterError`; match returns a status and computed `Allow`; dispatch returns `RouteOutcome`.
- TCP uses `i64` output codes preserving Winsock values plus negative validation constants.
- Server startup via `listen_config` exposes config codes and preserves transport init/listen/accept/close/cleanup errors. Legacy `listen` only exposes `bool`.
- `listen` loops across per-connection errors by design; use `serve_routed_once_config` or `serve_http_once_config` when the caller needs per-connection error codes.

## Security and resource limits

- Loopback default bind; configurable numeric IPv4 is explicit.
- `SO_EXCLUSIVEADDRUSE` prevents competing binds on Windows.
- Fixed stack ceilings for request/response (`16384` bytes), body (`8192`), target (`2048`), route params (`8`), query params (`32`), middleware (`16`).
- Parser rejects ambiguous framing, invalid headers, malformed line endings, and oversized requests before response generation.
- Serializer validates headers before writing and leaves output unchanged on failure.
- No dynamic C allocation; handles are opaque nonzero tokens closed once.
