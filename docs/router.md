# Feather Router and Middleware

Routing and middleware foundation for Feather. Implemented in `src/router.goose` and `src/app.goose`, re-exported through `src/feather.goose`. Uses the existing `HttpRequest`, `HttpResponse`, parser, serializer, and hardened server connection lifecycle.

## Goose capability constraint

Goose function values are compile-time generic arguments. They cannot be stored in variables, struct fields, arrays, or returned. A route table therefore cannot store function pointers.

Feather stores a handler tag in each route and a middleware tag in the router, then invokes one dispatcher function value passed to the generic dispatch/server functions. This keeps the router data plain, avoids unsafe references, and works with the verified Goose compiler.

See `docs/goose-findings.md` for the Phase 1 audit and probe evidence.

## Public API

Constants and enums:

```goose
let MAX_ROUTE_PARAMS = 8;
let MAX_ROUTE_PARAM_NAME_LEN = 32;
let MAX_ROUTE_PARAM_VALUE_LEN = MAX_HTTP_TARGET_LEN;
let MAX_MIDDLEWARE = 16;
let MAX_QUERY_PARAMS = 32;

enum RouterError {
    Ok,
    InvalidPattern,
    DuplicateRoute,
    UnsupportedMethod,
    TooManyMiddleware
}

enum RouteMatchStatus {
    NotFound,
    MethodNotAllowed,
    AutomaticOptions,
    Matched
}

enum MiddlewarePhase {
    Before,
    After
}

enum MiddlewareAction {
    Continue,
    Stop,
    Error
}

enum HandlerResult {
    Ok,
    Error
}

enum RouteOutcome {
    Handled,
    NotFound,
    MethodNotAllowed,
    MiddlewareStopped,
    Error
}
```

Types:

```goose
struct RouteParam {
    name: u8[..MAX_ROUTE_PARAM_NAME_LEN],
    value: u8[..MAX_ROUTE_PARAM_VALUE_LEN]
}

struct RouteParams {
    items: RouteParam[..MAX_ROUTE_PARAMS]
}

struct QueryParam {
    name: u8[..MAX_HTTP_TARGET_LEN],
    value: u8[..MAX_HTTP_TARGET_LEN],
    has_value: bool
}

struct QueryParams {
    items: QueryParam[..MAX_QUERY_PARAMS]
}

enum QueryParseStatus {
    Ok,
    MalformedEncoding,
    TooManyParameters
}

struct Route<H> {
    method: HttpMethod,
    pattern: u8[],
    handler: H
}

struct Router<H, M> {
    middleware: M[..MAX_MIDDLEWARE],
    routes: Route<H>[>..]
}

struct RouteMatch<H> {
    status: RouteMatchStatus,
    handler: H,
    params: RouteParams,
    allow: i64
}
```

`H` is the handler tag type (normally an enum). `M` is the middleware tag type (normally an enum). `Router` keeps middleware in a fixed limited array and routes in the final resizable field, as required by Goose's struct layout rules.

Registration and inspection:

```goose
fn new_router<H, M>() -> Router<H, M>

fn route<H, M>(
    router:  Router<H, M>&,
    method:  HttpMethod,
    pattern: const u8[:],
    handler: H
) -> RouterError

fn get<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn post<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn put<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn patch<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn delete<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn head<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn options<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError

fn use<H, M>(router: Router<H, M>&, middleware: M) -> RouterError

fn match_route<H, M>(
    router: const Router<H, M>&,
    method: HttpMethod,
    target: const u8[:]
) -> RouteMatch<H>

fn get_route_param(params: const RouteParams&, name: const u8[:]) -> const u8[:]
fn parse_query(target: const u8[:], out: QueryParams&) -> QueryParseStatus
fn get_query_param(params: const QueryParams&, name: const u8[:]) -> const u8[:]
```

Dispatch and server integration:

```goose
fn dispatch_request<H, M, HandlerF, MiddlewareF>(
    router:   const Router<H, M>&,
    request:  HttpRequest&,
    response: HttpResponse&
) -> RouteOutcome

fn handle_routed_connection<H, M, HandlerF, MiddlewareF>(
    connection: u64,
    router:     const Router<H, M>&,
    out_error:  i64&
) -> bool

fn handle_routed_connection_config<H, M, HandlerF, MiddlewareF>(
    connection: u64,
    router:     const Router<H, M>&,
    config:     const ServerConfig&,
    out_error:  i64&
) -> bool

fn serve_routed_once<H, M, HandlerF, MiddlewareF>(
    listener:  u64,
    router:    const Router<H, M>&,
    out_error: i64&
) -> bool

fn serve_routed_once_config<H, M, HandlerF, MiddlewareF>(
    listener:  u64,
    router:    const Router<H, M>&,
    config:    const ServerConfig&,
    out_error: i64&
) -> bool

fn listen<H, M, HandlerF, MiddlewareF>(
    app:  const Router<H, M>&,
    port: i32
) -> bool

fn listen_config<H, M, HandlerF, MiddlewareF>(
    app:       const Router<H, M>&,
    config:    const ServerConfig&,
    out_error: i64&
) -> bool
```

`HandlerF` must be callable as:

```goose
HandlerF(
    handler:  H,
    request:  HttpRequest&,
    params:   const RouteParams&,
    response: HttpResponse&
) -> HandlerResult
```

`MiddlewareF` must be callable as:

```goose
MiddlewareF(
    middleware: M,
    phase:      MiddlewarePhase,
    request:    HttpRequest&,
    response:   HttpResponse&
) -> MiddlewareAction
```

## Route patterns

Supported registration methods: `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD`, and `OPTIONS`.

- Static segment: `/users`, `/users/profile`.
- Parameter segment: `/users/:id`. The parameter matches exactly one non-empty path segment.
- Root: `/` matches only `/` (after query stripping).
- Multiple parameters: `/teams/:team/users/:id`.
- Trailing slash is distinct: `/users` and `/users/` are different patterns. A trailing slash is accepted on a pattern; matching does not normalize slashes. `/users//x`, `/users/42/`, and `/users/` do not match `/users/:id`.
- Query strings are ignored for matching: `/users/42?include=posts` matches `/users/:id`. `HttpRequest.target` keeps the raw request target.
- Captured route parameters decode valid `%HH` sequences once. `+` stays `+`; malformed escapes, decoded `/` or `\\`, and decoded control bytes make the route fail to match.
- `parse_query` reads the query portion separately. It decodes `%HH`, treats `+` as space, preserves repeated keys in input order, and `get_query_param` returns the first value. `has_value` distinguishes `flag` from `flag=`. Empty `&&` components are skipped. Malformed escapes return `MalformedEncoding`; more than 32 non-empty pairs return `TooManyParameters`. Errors clear the output.
- No wildcard, catch-all, optional segment, or regex is implemented.
- Patterns must start with `/`, be at most `MAX_HTTP_TARGET_LEN` (2048) bytes, contain printable non-space bytes, and not contain `?`.
- Parameter names must be 1..32 ASCII letters, digits, or `_`. Duplicate parameter names in one pattern are rejected. A route has at most `MAX_ROUTE_PARAMS` (8) parameters.
- Empty segments are rejected except for the root `/` and an optional single trailing slash on a non-root pattern.
- Registration rejects unsupported methods (`CONNECT`, `TRACE`) with `RouterError.UnsupportedMethod`.
- Duplicate registration is rejected with `RouterError.DuplicateRoute` when the method and equivalent pattern already exist. Parameter names are ignored for duplicate checks, so `/users/:id` and `/users/:name` are duplicates. Different methods on the same pattern are allowed.
- Registration copies the pattern into owned storage with `str(pattern)`. Matching uses slices and fixed `RouteParams` storage; it does not allocate.

## Matching and outcomes

`match_route` chooses the most specific matching pattern, comparing segments left to right; a static segment outranks a parameter segment. Registration order does not affect precedence. Routes with the same path shape may register different methods. `HEAD` uses an explicit `HEAD` handler first, then a `GET` handler. A `GET` route contributes both `GET` and `HEAD` to `Allow`.

Outcomes in `dispatch_request`:

- Matched route: calls `HandlerF`. `HandlerResult.Ok` keeps the handler's response. `HandlerResult.Error` replaces the response with `500 Internal Server Error`.
- No path match: `404 Not Found`, plain-text body `Not Found`.
- Path matches another method: `405 Method Not Allowed`, plain-text body `Method Not Allowed`, with `Allow` listing methods on the most specific matching pattern. `Allow` order is `GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS`. A registered `GET` adds `HEAD`; automatic OPTIONS adds `OPTIONS`.
- Middleware early stop: `RouteOutcome.MiddlewareStopped`; no handler runs.
- Middleware or handler error: `RouteOutcome.Error`; the response is replaced with `500 Internal Server Error`.

An explicit `OPTIONS` route runs normally. Otherwise, a matching path returns automatic `204 No Content` with its `Allow` header. An unmatched path returns `404`. Unsupported methods recognized by the HTTP parser (currently `CONNECT` and `TRACE`) receive `405` on a matching path; unknown method tokens receive parser-level `501` before middleware.

`HEAD` response bodies are omitted by the existing serializer while `Content-Length` reflects the body the handler set. An explicit `HEAD` handler may set headers and a body; only headers and the computed length reach the wire. A `GET` route used as a `HEAD` fallback behaves the same way.

## Middleware contract

Middleware is a list of tags in registration order, up to `MAX_MIDDLEWARE` (16). `use` returns `RouterError.TooManyMiddleware` when full.

`dispatch_request` resets the response to `200`, clears headers and body, and sets `Connection: close` before middleware runs. It then executes:

1. `Before` phase in registration order. Each middleware may mutate the request and response.
   - `Continue`: proceed to the next middleware.
   - `Stop`: stop the before chain and skip routing/handler dispatch. The current response is kept.
   - `Error`: stop the before chain, skip routing/handler dispatch, and replace the response with `500 Internal Server Error`.
2. Route matching and handler dispatch, unless stopped.
3. `After` phase in reverse order for every middleware whose `Before` phase was entered.
   - `Continue`: proceed to the next outer middleware.
   - `Stop`: stop the after chain; the current response is kept.
   - `Error`: replace the response with `500 Internal Server Error` and stop the after chain.

A middleware `Stop` or `Error` in the `After` phase affects only postprocessing; it cannot undo a response already sent because the response is serialized after `dispatch_request` returns.

Framework-generated `404`, `405`, automatic `OPTIONS`, and `500` responses replace the response value. Response headers or body set by earlier `Before` middleware on a response that later becomes one of those responses are discarded. Early responses (`Stop` in `Before`) and normal handler responses keep before-middleware changes. `After` middleware always sees the final response and can add headers or modify the body.

There is no Express-style runtime `next()` function. Goose can pass compile-time function values through generic parameters, and a fixed chain can be written as nested generic functions with an adapter, but function values cannot be stored in a runtime middleware list. Feather therefore uses enum tags plus the `Before`/`After` contract. This is the simplest safe middleware contract supported by Goose.

## Server integration

`handle_routed_connection` delegates receive, parse, timeout, parse-error response, shutdown, bounded drain, and close behavior to `handle_http_connection_with` in `src/server.goose`. The config version uses `ServerConfig` request/response limits through `handle_http_connection_config_with`; defaults preserve the original limits and timeouts. It supplies a response builder that calls `dispatch_request`.

`serve_routed_once` accepts one connection, applies default server receive/send timeouts and the default total request deadline, handles one request, closes the connection exactly once, and returns. `serve_routed_once_config` validates `ServerConfig` before accepting, applies configured socket timeouts and total request-read deadline, and enforces configured request/response size ceilings. A deadline expiry or receive timeout closes the connection without a response and reports `TCP_ERROR_TIMEOUT` through `out_error`; the next call starts with a fresh deadline. Both return `false` when configuration validation or `accept` fails; connection handling errors are reported through `out_error`. `listen_config` validates config, parses numeric IPv4 bind address, binds with `tcp_listen_ipv4`, loops `serve_routed_once_config`, and closes/cleans up while preserving the first fatal error. `listen` is the default-config compatibility wrapper returning only `bool`. There is no graceful shutdown or signal handling. See `docs/public-api.md` for `ServerConfig` fields and error codes.

## Usage example

```goose
enum Handler { Home, User }
enum Middleware { Log }

fn handle(
    handler:  Handler,
    request:  HttpRequest&,
    params:   const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    if handler == Handler.Home {
        set_body(response, "home");
        return HandlerResult.Ok;
    }
    set_body(response, get_route_param(params, "id"));
    return HandlerResult.Ok;
}

fn middleware(
    mw:       Middleware,
    phase:    MiddlewarePhase,
    request:  HttpRequest&,
    response: HttpResponse&
) -> MiddlewareAction {
    return MiddlewareAction.Continue;
}

fn main() {
    var app: Router<Handler, Middleware> = new_router<Handler, Middleware>();
    assert(app.get("/", Handler.Home) == RouterError.Ok);
    assert(app.get("/users/:id", Handler.User) == RouterError.Ok);
    assert(app.use(Middleware.Log) == RouterError.Ok);
    var config = default_server_config();
    config.port = 8080;
    var error: i64 = 0;
    if !app.listen_config(config, error, handle, middleware) {
        print("Server error: ", error);
    }
}
```

`examples/routed_server.goose` is a runnable raw-API server with static, parameter, POST, HEAD, and OPTIONS routes plus middleware. `examples/rest_api.goose` is a generator-based in-memory REST API using `ServerConfig`, named handlers/middleware, query parsing, CRUD routes, JSON responses, and framework 404/405 behavior. See `docs/dx-design.md` for the full example/API design and `docs/generator.md` for generator-time route validation and `listen_config` transformation.

## Tests

`tests/router_test.goose` covers:

- Every supported method.
- Static, parameter, root, and multi-parameter routes.
- Trailing slash policy and query stripping.
- Overlapping prefixes and static-over-parameter precedence.
- Not found, method not allowed, `Allow` formatting, and `HEAD` fallback.
- Explicit `HEAD`, automatic and explicit `OPTIONS` behavior.
- Middleware before/after order, request and response processing, early stop, before/after error behavior, and middleware capacity.
- Duplicate registration and malformed patterns.
- Query parsing, percent decoding, encoded separators, and malformed escapes.
- 404/405 middleware response mutation behavior.
- Routed TCP requests through `serve_routed_once` (GET, HEAD, POST, 405, OPTIONS).
- Real curl integration checks in `tests/router_curl_integration.ps1` after building `tests/router_curl_server.goose`.
- `listen` failure cleanup path.

## Known limitations

- No concurrency, keep-alive, TLS, or HTTP/2.
- Handler and middleware behavior is represented by tags plus dispatcher functions because Goose function values cannot be stored. Adding a new handler or middleware means extending the tag enum and dispatcher.
- No runtime route removal or route introspection API beyond the public fields.
- No trailing-slash normalization, wildcard/catch-all routes, regex routes, or fragment handling. Query parsing supports at most 32 pairs; malformed route parameter encoding produces 404 through ordinary route matching.
- Route parameters are limited to 8 per route, 32-byte names, and target-length values. Parameter slices returned by `get_route_param` are valid only while the `RouteParams` value is alive; copy them into owned storage to keep them beyond dispatch.
- `match_route` requires `default<H>()` for its no-match result; handler tag types should be default-constructible enums.
- `404`/`405`/`500` framework responses replace prior before-middleware response changes as described above.
- `listen` blocks forever until accept fails and does not handle OS shutdown signals.
- Parse errors are handled before routing by the server and use the server's parser error status mapping (`400`, `413`, `414`, `501`, `505`).
- Response serialization uses `config.max_response_len`, bounded by `MAX_HTTP_RESPONSE_LEN`; oversized responses return `SERVER_ERROR_RESPONSE_TOO_LARGE` and invalid response headers return `SERVER_ERROR_RESPONSE_INVALID`.
