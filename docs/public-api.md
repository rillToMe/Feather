# Feather Public API

This document classifies the declarations visible through Feather's package entry point and describes the supported import, routing, middleware, configuration, and error contracts.

## Tested compiler and platform

Verified on this machine with:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
```

Feather claims compatibility only with the tested Goose v2026.6 compiler and Windows Winsock2. No other Goose versions or platforms are tested.

## Import contract

Feather's package root is `src/` (it contains `feather.goose` and `feather.build`). Import the single entry point:

```goose
import feather from "../src";
import std;

fn main() {
    var app: Router<MyHandler, MyMiddleware> = new_router<MyHandler, MyMiddleware>();
    assert(app.get("/", MyHandler.Home) == RouterError.Ok);
}
```

Verified Goose import and namespace behavior:

- Importing `feather` loads `src/feather.goose` and its transitive module imports (`http`, `router`, `server`, `tcp`, `app`, `facade`). Declarations from the non-namespaced modules are visible without qualification; facade declarations are qualified under `feather::`.
- Goose modules have no re-export or privacy syntax. Namespaced declarations remain qualified (`namespace::name`), and a `namespace alias = target;` declaration is file-local. An alias declared inside a package does not reach the importing program.
- A namespace does not create a second import layer. Adding namespaces to internal modules would not hide them; callers could still name them with qualification. Feather therefore keeps the single unqualified entry point and classifies lower-level declarations as experimental or internal below.
- Only the root file declares packages. Prefer importing the `feather` entry point rather than individual internal modules.

Goose function values are compile-time generic arguments. They cannot be stored in variables, struct fields, arrays, or returned. Feather therefore stores enum handler and middleware tags in routes, then passes dispatcher function values to generic dispatch/server functions. This is intentional and is not replaced by runtime function pointers.

## Public API

These are the supported, stable declarations exported through `import feather from "../src";`.

### HTTP primitives and headers (`src/http.goose`)

```goose
let MAX_HTTP_TARGET_LEN = 2048;
let MAX_HTTP_BODY_LEN = 8192;

enum HttpMethod { Get, Head, Post, Put, Delete, Connect, Options, Trace, Patch }
enum HttpVersion { Http10, Http11 }
struct HttpHeader { name: u8[], value: u8[] }
enum HttpHeaderError { Ok, InvalidName, InvalidValue }
struct HttpRequest {
    method: HttpMethod,
    target: u8[..MAX_HTTP_TARGET_LEN],
    version: HttpVersion,
    body: u8[..MAX_HTTP_BODY_LEN],
    headers: HttpHeader[>..],
}
struct HttpResponse {
    status: i32,
    body: u8[..MAX_HTTP_BODY_LEN],
    headers: HttpHeader[>..],
}
enum SerializeError { Ok, BufferTooSmall, InvalidHeader }

fn add_header(headers: HttpHeader[>..]&, name: const u8[:], value: const u8[:]) -> HttpHeaderError
fn get_header(headers: HttpHeader[>..]&, name: const u8[:]) -> u8[:]
fn has_header(headers: HttpHeader[>..]&, name: const u8[:]) -> bool
fn remove_header(headers: HttpHeader[>..]&, name: const u8[:])
fn set_header(response: HttpResponse&, name: const u8[:], value: const u8[:]) -> HttpHeaderError
fn validate_header_name(name: const u8[:]) -> HttpHeaderError
fn validate_header_value(value: const u8[:]) -> HttpHeaderError
fn validate_header(name: const u8[:], value: const u8[:]) -> HttpHeaderError
fn validate_headers(headers: const HttpHeader[>..]&) -> HttpHeaderError
fn validate_response_headers(response: const HttpResponse&) -> HttpHeaderError

fn new_response(status: i32) -> HttpResponse
fn set_status(response: HttpResponse&, status: i32)
fn set_body(response: HttpResponse&, body: const u8[:])
fn set_body_checked(response: HttpResponse&, body: const u8[:]) -> bool

fn is_valid_http_status(status: i32) -> bool
fn is_informational_status(status: i32) -> bool
fn is_success_status(status: i32) -> bool
fn is_redirect_status(status: i32) -> bool
fn is_client_error_status(status: i32) -> bool
fn is_server_error_status(status: i32) -> bool

fn serialize_request<B>(request: const HttpRequest&, out: B&) -> bool
fn serialize_response<B>(response: const HttpResponse&, out: B&) -> bool
fn serialize_response<B>(response: const HttpResponse&, version: HttpVersion, out: B&) -> bool
fn serialize_response<B>(response: const HttpResponse&, method: HttpMethod, out: B&) -> bool
fn serialize_response<B>(response: const HttpResponse&, method: HttpMethod, version: HttpVersion, out: B&) -> bool

fn serialize_request_checked<B>(request: const HttpRequest&, out: B&) -> SerializeError
fn serialize_response_checked<B>(response: const HttpResponse&, out: B&) -> SerializeError
fn serialize_response_checked<B>(response: const HttpResponse&, version: HttpVersion, out: B&) -> SerializeError
fn serialize_response_checked<B>(response: const HttpResponse&, method: HttpMethod, out: B&) -> SerializeError
fn serialize_response_checked<B>(response: const HttpResponse&, method: HttpMethod, version: HttpVersion, out: B&) -> SerializeError
```

The legacy `bool` serializers remain supported. `serialize_*_checked` distinguishes invalid headers from insufficient output capacity. Both leave output unchanged on failure.

### HTTP parser (`src/http.goose`)

```goose
enum ParseStatus { Ok, Incomplete, Error }
enum ParseError {
    NoError, MalformedLineEnding, MalformedRequestLine, UnsupportedMethod,
    UnsupportedVersion, TargetTooLong, MalformedHeader, InvalidHeaderName,
    InvalidHeaderValue, MissingHost, DuplicateHost, InvalidHost,
    InvalidContentLength, ContentLengthOverflow, ConflictingContentLength,
    BodyTooLarge, UnsupportedTransferEncoding, ConflictingFraming
}
struct ParseResult { status: ParseStatus, error: ParseError, consumed: i64 }
fn parse_request(input: const u8[:], request: HttpRequest&) -> ParseResult
```

`parse_request` preserves raw request-target bytes in `HttpRequest.target`. See `docs/http-parser.md`.

### Router and query parsing (`src/router.goose`)

```goose
let MAX_ROUTE_PARAMS = 8;
let MAX_ROUTE_PARAM_NAME_LEN = 32;
let MAX_ROUTE_PARAM_VALUE_LEN = MAX_HTTP_TARGET_LEN;
let MAX_MIDDLEWARE = 16;
let MAX_QUERY_PARAMS = 32;
let ROUTE_ALLOW_GET = 1;
let ROUTE_ALLOW_HEAD = 2;
let ROUTE_ALLOW_POST = 4;
let ROUTE_ALLOW_PUT = 8;
let ROUTE_ALLOW_PATCH = 16;
let ROUTE_ALLOW_DELETE = 32;
let ROUTE_ALLOW_OPTIONS = 64;

enum RouterError { Ok, InvalidPattern, DuplicateRoute, UnsupportedMethod, TooManyMiddleware }
enum RouteMatchStatus { NotFound, MethodNotAllowed, AutomaticOptions, Matched }
enum MiddlewarePhase { Before, After }
enum MiddlewareAction { Continue, Stop, Error }
enum HandlerResult { Ok, Error }
enum RouteOutcome { Handled, NotFound, MethodNotAllowed, MiddlewareStopped, Error }
enum QueryParseStatus { Ok, MalformedEncoding, TooManyParameters }

struct RouteParam { name: u8[..MAX_ROUTE_PARAM_NAME_LEN], value: u8[..MAX_ROUTE_PARAM_VALUE_LEN] }
struct RouteParams { items: RouteParam[..MAX_ROUTE_PARAMS] }
struct QueryParam { name: u8[..MAX_HTTP_TARGET_LEN], value: u8[..MAX_HTTP_TARGET_LEN], has_value: bool }
struct QueryParams { items: QueryParam[..MAX_QUERY_PARAMS] }
struct Route<H> { method: HttpMethod, pattern: u8[], handler: H }
struct Router<H, M> { middleware: M[..MAX_MIDDLEWARE], routes: Route<H>[>..] }
struct RouteMatch<H> { status: RouteMatchStatus, handler: H, params: RouteParams, allow: i64 }

fn new_router<H, M>() -> Router<H, M>
fn route<H, M>(router: Router<H, M>&, method: HttpMethod, pattern: const u8[:], handler: H) -> RouterError
fn get<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn post<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn put<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn patch<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn delete<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn head<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn options<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError
fn use<H, M>(router: Router<H, M>&, middleware: M) -> RouterError

fn match_route<H, M>(router: const Router<H, M>&, method: HttpMethod, target: const u8[:]) -> RouteMatch<H>
fn get_route_param(params: const RouteParams&, name: const u8[:]) -> const u8[:]
fn parse_query(target: const u8[:], out: QueryParams&) -> QueryParseStatus
fn get_query_param(params: const QueryParams&, name: const u8[:]) -> const u8[:]
```

Route behavior:

- Supported registration methods: `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD`, `OPTIONS`. `CONNECT` and `TRACE` are recognized by the parser but cannot be registered.
- Patterns start with `/`; static and `:name` segments are supported. Parameter names allow ASCII letters, digits, and `_`, 1-32 bytes, unique per pattern, at most 8 per route.
- Empty segments are rejected except root `/` and a single trailing slash on non-root patterns. Trailing slash is significant. No wildcard, catch-all, regex, or normalization exists.
- Duplicate registration returns `RouterError.DuplicateRoute` when the method and equivalent pattern shape already exist. Parameter names do not distinguish duplicates. Different methods on the same pattern shape are allowed.
- Matching is deterministic: static segments outrank parameter segments from left to right, independent of registration order. Overlapping static/parameter routes resolve to the most specific matching pattern.
- Captured route parameters are percent-decoded once. `+` stays `+`. Malformed escapes, decoded `/`, `\`, or control bytes make that pattern fail to match. Raw `request.target` remains unchanged.
- Query strings are discarded for path matching but parsed separately by `parse_query`: `%HH` decoding, `+` as space, repeated keys preserved in order, first value returned by `get_query_param`, valueless keys distinguished by `has_value`, empty components skipped, malformed escapes return `MalformedEncoding`, and more than 32 non-empty pairs return `TooManyParameters`. Errors clear output.
- `HEAD` uses an explicit `HEAD` route first, then falls back to `GET`. `Allow` includes `HEAD` when `GET` exists.
- Without an explicit `OPTIONS` route, a matching path returns automatic `204 No Content` with `Allow`. Unmatched paths return `404`; unsupported parser methods on a matching path return `405`.
- Framework-generated `404`, `405`, automatic `OPTIONS`, and `500` responses replace prior response mutations. `After` middleware sees the final response and may add or change headers/body.

### Request/Response facade (`src/facade.goose`)

Declarations are in namespace `feather`. See `docs/request-response.md` for ownership, query scratch, and dispatcher integration semantics.

```goose
enum ResponseStatusError { Ok, OutOfRange }
enum ResponseBodyError { Ok, TooLarge }
enum ResponseJsonError { Ok, TooLarge, InvalidJson }

struct QueryResult {
    status: QueryParseStatus,
    found: bool,
    has_value: bool,
    value: const u8[:],
}
// Request and Response facade structs have internal fields; use the helpers below.

fn create<H, M>() -> Router<H, M>
fn new_request(raw: const HttpRequest&, params: const RouteParams&) -> Request
fn new_response(status: i32) -> Response
fn wrap_response(raw: const HttpResponse&) -> Response
fn commit_response(facade: const Response&, raw: HttpResponse&)

fn method(request: const Request&) -> HttpMethod
fn path(request: const Request&) -> const u8[:]
fn param(request: const Request&, name: const u8[:]) -> const u8[:]
fn query(request: const Request&, name: const u8[:], scratch: QueryParams&) -> QueryResult
fn header(request: const Request&, name: const u8[:]) -> const u8[:]
fn has_header(request: const Request&, name: const u8[:]) -> bool
fn body(request: const Request&) -> const u8[:]

fn status(response: Response&, code: i32) -> ResponseStatusError
fn header(response: Response&, name: const u8[:], value: const u8[:]) -> HttpHeaderError
fn content_type(response: Response&, value: const u8[:]) -> HttpHeaderError
fn send(response: Response&, value: const u8[:]) -> ResponseBodyError
fn json(response: Response&, value: const u8[:]) -> ResponseJsonError
```

`Request` and `Response` methods are reached through UFCS (`req.method()`, `res.send(...)`). `Request` borrows the raw request and route params; query results borrow the caller-owned `QueryParams` scratch. `Response` owns a copied `HttpResponse`; dispatchers use `wrap_response` before invoking a handler and `commit_response` after a successful handler call. `status` accepts `100..599`; `header`/`content_type` reuse `set_header` validation and replacement; `send` uses `set_body_checked` and rejects bodies over `MAX_HTTP_BODY_LEN`. `json` accepts one pre-serialized JSON value up to `MAX_HTTP_BODY_LEN`, validates it with the Goose standard library `json` reader before mutation, and on success replaces `Content-Type` with `application/json` and the body; `TooLarge` and `InvalidJson` leave the response unchanged. Generic `res.json(object)` reflection serialization is deferred; see `docs/dx-design.md`. Configured `ServerConfig.max_response_len` remains enforced by the checked response serializer.

### Application and server (`src/app.goose`, `src/server.goose`)

```goose
let MAX_HTTP_REQUEST_LEN = 16384;
let MAX_HTTP_RESPONSE_LEN = 16384;
let MAX_SERVER_BIND_ADDRESS_LEN = 15;
let SERVER_RECV_TIMEOUT_MS = 5000;
let SERVER_SEND_TIMEOUT_MS = 5000;
let SERVER_REQUEST_TIMEOUT_MS = 5000;
let SERVER_ERROR_RESPONSE_TOO_LARGE = -5;
let SERVER_ERROR_RESPONSE_INVALID = -7;
let SERVER_ERROR_INVALID_BIND_ADDRESS = -8;
let SERVER_ERROR_INVALID_PORT = -9;
let SERVER_ERROR_INVALID_TIMEOUT = -10;
let SERVER_ERROR_INVALID_REQUEST_LIMIT = -11;
let SERVER_ERROR_INVALID_RESPONSE_LIMIT = -12;
let SERVER_ERROR_INVALID_REQUEST_TIMEOUT = -13;

enum ServerConfigError {
    Ok, InvalidBindAddress, InvalidPort, InvalidTimeout,
    InvalidRequestLimit, InvalidResponseLimit, InvalidRequestTimeout
}

struct ServerConfig {
    bind_address: u8[..MAX_SERVER_BIND_ADDRESS_LEN],
    port: i32,
    recv_timeout_ms: i32,
    send_timeout_ms: i32,
    request_timeout_ms: i32 = SERVER_REQUEST_TIMEOUT_MS,
    max_request_len: i64,
    max_response_len: i64,
}

fn default_server_config() -> ServerConfig
fn set_server_bind_address(config: ServerConfig&, address: const u8[:]) -> ServerConfigError
fn validate_server_config(config: const ServerConfig&) -> ServerConfigError
fn server_config_error_message(error: ServerConfigError) -> const u8[:]
fn server_error_message(code: i64) -> const u8[:]
fn dispatch_request<H, M, HandlerF, MiddlewareF>(router: const Router<H, M>&, request: HttpRequest&, response: HttpResponse&) -> RouteOutcome
fn handle_routed_connection<H, M, HandlerF, MiddlewareF>(connection: u64, router: const Router<H, M>&, out_error: i64&) -> bool
fn handle_routed_connection_config<H, M, HandlerF, MiddlewareF>(connection: u64, router: const Router<H, M>&, config: const ServerConfig&, out_error: i64&) -> bool
fn serve_routed_once<H, M, HandlerF, MiddlewareF>(listener: u64, router: const Router<H, M>&, out_error: i64&) -> bool
fn serve_routed_once_config<H, M, HandlerF, MiddlewareF>(listener: u64, router: const Router<H, M>&, config: const ServerConfig&, out_error: i64&) -> bool
fn listen<H, M, HandlerF, MiddlewareF>(app: const Router<H, M>&, port: i32) -> bool
fn listen_config<H, M, HandlerF, MiddlewareF>(app: const Router<H, M>&, config: const ServerConfig&, out_error: i64&) -> bool

fn handle_http_connection_with<RespondF>(connection: u64, out_error: i64&) -> bool
fn handle_http_connection_config_with<RespondF>(connection: u64, config: const ServerConfig&, out_error: i64&) -> bool
fn handle_http_connection(connection: u64, out_error: i64&) -> bool
fn serve_http_once(listener: u64, out_error: i64&) -> bool
fn serve_http_once_config(listener: u64, config: const ServerConfig&, out_error: i64&) -> bool
```

`HandlerF` signature is `(handler: H, request: HttpRequest&, params: const RouteParams&, response: HttpResponse&) -> HandlerResult`. `MiddlewareF` signature is `(middleware: M, phase: MiddlewarePhase, request: HttpRequest&, response: HttpResponse&) -> MiddlewareAction`. Both are compile-time generic function values supplied after regular arguments.

### `ServerConfig`

`default_server_config()` returns safe defaults:

| Field | Default | Rule |
| --- | --- | --- |
| `bind_address` | `"127.0.0.1"` | Canonical numeric IPv4 dotted decimal, 0-255 per octet, no leading zeros, 1-15 bytes. No DNS or IPv6. |
| `port` | `8080` | `0..65535`; `0` requests an ephemeral port in transport APIs. |
| `recv_timeout_ms` | `5000` | Non-negative; `0` disables the per-receive socket timeout. |
| `send_timeout_ms` | `5000` | Non-negative; `0` disables the per-send socket timeout. |
| `request_timeout_ms` | `5000` | Non-negative; `0` disables the total request-reading deadline. |
| `max_request_len` | `16384` | `1..MAX_HTTP_REQUEST_LEN`; bounds the inline receive buffer. |
| `max_response_len` | `16384` | `1..MAX_HTTP_RESPONSE_LEN`; bounds the serialization output buffer. |

`request_timeout_ms` has a struct field default (`= SERVER_REQUEST_TIMEOUT_MS`), so named `ServerConfig` literals that omit it still receive the default; `default_server_config()` sets it explicitly. Negative values fail `validate_server_config` with `ServerConfigError.InvalidRequestTimeout` and `listen_config` with `SERVER_ERROR_INVALID_REQUEST_TIMEOUT` (`-13`).

`set_server_bind_address(config, address)` validates the canonical numeric IPv4 address before mutating `bind_address`; invalid input returns `ServerConfigError.InvalidBindAddress` and leaves the previous address unchanged, avoiding a limited-array capacity abort for over-long input. Direct assignment of valid string literals such as `config.bind_address = "0.0.0.0";` is also verified. `server_config_error_message` and `server_error_message` return short actionable text for the typed configuration errors and numeric `SERVER_ERROR_*`/transport codes used by `listen_config`.

The request deadline is a single absolute monotonic deadline (`tcp_now_ms()` uses `GetTickCount64`) started after the accepted connection passes config validation and socket timeout setup, before the first request read. It covers the complete request-reading phase: request line, headers, and body across all receives. Each receive also waits at most `recv_timeout_ms` when non-zero, so the effective wait is the smaller bound; progress on an incomplete request never extends the total deadline. Expiry stops reading, sends no HTTP response, closes the connection once, and reports `TCP_ERROR_TIMEOUT` (`10060`) through `out_error`; the server loop continues with the next connection. The deadline does not cover blocking `accept`, handler/middleware execution, serialization, response send, drain, or close. Setting `request_timeout_ms = 0` disables the total deadline; setting `recv_timeout_ms = 0` disables the per-receive bound; both `0` makes receive blocking until data, EOF, or error.

Config limits are actually enforced: request buffers use runtime limited-array capacity and `413` is sent when the buffer fills without a complete request, responses use checked serialization with capacity `max_response_len`, and configured timeouts are applied per accepted connection. Limits remain capped by `MAX_HTTP_REQUEST_LEN` / `MAX_HTTP_RESPONSE_LEN` to keep stack buffers bounded; POSIX, TLS, DNS, IPv6, and accept timeouts are not implemented. `ServerConfig.bind_address` accepts numeric IPv4 only, including loopback and `0.0.0.0`; binding outside loopback is a deployment choice, not enabled by default.

Usage:

```goose
var app: Router<Handler, Middleware> = new_router<Handler, Middleware>();
assert(app.get("/users/:id", Handler.User) == RouterError.Ok);
assert(app.use(Middleware.Log) == RouterError.Ok);

var config = default_server_config();
config.port = 8080;
config.recv_timeout_ms = 3000;
config.send_timeout_ms = 3000;
config.request_timeout_ms = 3000;

var error: i64 = 0;
if !app.listen_config(config, error, handle, middleware) {
    print("Server startup failed: ", error);
}
```

`listen(port, ...)` remains as a convenience wrapper using default configuration. It returns only `bool`; use `listen_config` to receive a configuration, transport, accept, close, or cleanup error code.

## Experimental API

These declarations are visible because Goose has no privacy or re-export hiding. They support embedding, examples, and tests; prefer the public API above.

- Low-level transport (`src/tcp.goose`): `TCP_ERROR_NONE`, `TCP_ERROR_INVALID_PORT`, `TCP_ERROR_INVALID_HANDLE`, `TCP_ERROR_INVALID_ARGUMENT`, `TCP_ERROR_SEND_FAILED`, `TCP_ERROR_INVALID_TIMEOUT`, `TCP_ERROR_TIMEOUT`, `TCP_DEFAULT_TIMEOUT_MS`, `tcp_init`, `tcp_cleanup`, `tcp_listen`, `tcp_listen_ipv4`, `tcp_accept`, `tcp_connect`, `tcp_set_timeouts`, `tcp_now_ms`, `tcp_shutdown_send`, `tcp_recv`, `tcp_recv_until`, `tcp_send`, `tcp_close`. These are Winsock transport internals and test/client helpers, not the application API.
- Server hello/test helpers: `write_hello_response`, `build_hello_response`.

## Internal implementation details

Do not call these from applications; they may change without notice.

- `src/http.goose`: `http_write_bytes`, `http_write_i64`, `http_write_header`, `http_method_name`, `http_version_name`, `http_reason_phrase`, `http_status_is_bodyless`, `http_status_forbids_content_length`, `http_serialize_response`, `http_parse_result`, `http_parse_ok`, `http_parse_incomplete`, `http_parse_error`, `http_is_ows`, `http_is_token_char`, `http_is_valid_value_byte`, `http_scan_line`, `http_method_parse_error`, `http_method_parse_ok`, `http_parse_method`, `http_request_line_error`, `http_request_line_incomplete`, `http_parse_request_line`, `http_parse_content_length`, `ascii_lower`, `header_name_equals`; types `HttpLineStatus`, `HttpLineScan`, `HttpMethodParse`, `HttpRequestLineParse`, `HttpContentLengthParse`.
- `src/router.goose`: `RouteSegment`, `is_supported_route_method`, `http_method_bit`, `is_route_param_name_char`, `validate_route_pattern`, `route_next_segment`, `route_hex_value`, `route_decode_component`, `route_patterns_equivalent`, `route_match_pattern`, `route_pattern_precedes`, `append_allow_method`, `build_options_response`, `build_not_found_response`, `build_method_not_allowed_response`.
- `src/app.goose`: `build_internal_error_response`.
- `src/facade.goose`: fields `Request.raw`, `Request.params`, `Response.raw` are implementation details despite Goose's lack of privacy; construct and commit facades through the public helpers.
- `src/server.goose`: `parse_ipv4_address`, `server_config_error_code`, `send_http_response`, `parse_error_status`, `send_error_response`, `finish_http_connection`, `receive_http_bytes`, `SERVER_DRAIN_TIMEOUT_MS`, `MAX_HTTP_DRAIN_LEN`, `MAX_HTTP_DRAIN_READS`, `HTTP_DRAIN_BUFFER_LEN`.
- `src/tcp.goose` declarations bind C transport symbols in `src/tcp_transport.c`; C remains limited to socket/transport operations.

## Deprecated API

None in Feather's own declarations. The legacy `bool` serializers and `listen(port, ...)` remain supported compatibility APIs; the `bool` serializers lose failure reason, so use `serialize_*_checked` when the distinction matters. The old Goose `extern "symbol" fn` syntax is not used by this project; all C bindings use `extern fn ... = "symbol"`.

## Error model and propagation

| Layer | Type / channel | Behavior |
| --- | --- | --- |
| Header validation | `HttpHeaderError` | `InvalidName` / `InvalidValue` returned by validation, `add_header`, `set_header`; invalid mutation is not applied. `set_header` replaces matching headers only after validation. |
| Request/Response facade | `ResponseStatusError`, `HttpHeaderError`, `ResponseBodyError`, `ResponseJsonError`; `QueryResult` | `status` returns `OutOfRange` and leaves status unchanged outside `100..599`; `header`/`content_type` return existing `HttpHeaderError` without partial mutation; `send` returns `TooLarge` above `MAX_HTTP_BODY_LEN` without clearing prior body; `json` returns `TooLarge` or `InvalidJson` without mutating status, headers, or body, and on `Ok` replaces `Content-Type` with `application/json` and the body; query parse failures return `MalformedEncoding`/`TooManyParameters` with cleared scratch and missing result. |
| Parser | `ParseResult` (`ParseStatus`, `ParseError`) | `Ok` fills request and reports exact `consumed`; `Incomplete` leaves request untouched; `Error` carries a specific `ParseError` and leaves request untouched. |
| Serializer | `SerializeError` via `serialize_*_checked`; legacy `bool` wrappers | Checked results distinguish `InvalidHeader` from `BufferTooSmall` and leave output unchanged on failure. Legacy bool wrappers return false for either cause. |
| Router registration | `RouterError` | `InvalidPattern`, `DuplicateRoute`, `UnsupportedMethod`, `TooManyMiddleware`; failed registration leaves routes/middleware unchanged. |
| Route match | `RouteMatchStatus` + `allow` bitmask | `Matched`, `AutomaticOptions`, `MethodNotAllowed`, `NotFound`; computed `allow` never advertises unregistered methods and adds `HEAD` for `GET` and `OPTIONS` for automatic OPTIONS. |
| Dispatch and middleware | `HandlerResult`, `MiddlewareAction`, `RouteOutcome` | Handlers signal success/error; middleware signals Continue/Stop/Error in Before/After; dispatch returns Handled, NotFound, MethodNotAllowed, MiddlewareStopped, or Error. Error responses are `500`. |
| Server config/startup | `ServerConfigError` + `i64 out_error` | `set_server_bind_address` validates before mutation; `validate_server_config` gives a specific config error, including `InvalidRequestTimeout` for negative `request_timeout_ms`; `server_config_error_message`/`server_error_message` describe config and numeric error codes. `listen_config` returns `false` and sets negative `SERVER_ERROR_*` config codes (including `SERVER_ERROR_INVALID_REQUEST_TIMEOUT = -13`) or preserves transport init/listen/accept/close/cleanup error codes. First failure wins; cleanup errors are not hidden. |
| TCP transport | `i64 out_error` | `0` success; positive Winsock codes (for example `TCP_ERROR_TIMEOUT == 10060`) or negative Feather validation codes preserved from C. `listen` discards this detail by design; `listen_config` and `serve_*_once` expose it. |
| Server connection | `bool` + `i64 out_error` | Serialization failures set `SERVER_ERROR_RESPONSE_TOO_LARGE` or `SERVER_ERROR_RESPONSE_INVALID`; timeout/send/recv errors preserve transport codes. A request deadline or receive timeout sets `TCP_ERROR_TIMEOUT`, sends no response, and closes once. Parse errors become HTTP `400/413/414/501/505` responses before routing. |

## Verification scope

`tests/api_test.goose`, `tests/request_response_test.goose`, `tests/tcp_transport_test.goose`, `tests/tcp_transport_c_test.c`, and `tests/server_reliability_integration.ps1` verify request-deadline defaults/validation, silent and incomplete slow clients, trickle timeout and within-deadline trickle success, disconnect cleanup, exact and over-limit request/response boundaries, serializer failures with zero bytes, parse-error responses, recovery of subsequent connections, Request borrowing/query scratch, Response no-partial-mutation behavior, `res.json` validation/size limits, and `ServerConfig` helper/message behavior. Only Windows Winsock2 on loopback with the listed toolchain is tested.

Unverified or absent: POSIX/other Winsock versions; non-loopback network faults; aggregate handler/middleware or response-send deadlines (the request deadline covers reception only); accept timeout or signal shutdown; deterministic `WSAEINTR` and mid-write failure injection on the server path (the send loop and peer-reset paths are tested in C). Timeout expiry closes without a `408` response.

## Known limitations

- No concurrency, keep-alive, pipelining, TLS, HTTP/2, or POSIX backend.
- SDK exposes all declarations because Goose lacks privacy/re-export controls; classification is documentation-enforced.
- Handler/middleware tags need enum dispatcher functions; adding a handler or middleware requires extending the enum and dispatcher.
- Numeric IPv4 bind address only; listener `accept` remains blocking without an accept timeout. `request_timeout_ms` bounds request reception only, not handler/middleware runtime, response send, drain, or close; Winsock `SO_RCVTIMEO`/`SO_SNDTIMEO` bound individual receive/send calls rather than aggregate phases. Expiry closes the connection without a `408` response.
- `request_timeout_ms = 0` disables the total request deadline and `recv_timeout_ms = 0` disables the per-receive timeout; with both `0`, receive blocks until data, EOF, or error.
- `max_request_len`/`max_response_len` cannot exceed compile-time stack ceilings (`16384` bytes each). Bodies remain limited to `MAX_HTTP_BODY_LEN` (8192) and targets to `MAX_HTTP_TARGET_LEN` (2048).
- Route parameters are limited to 8 per route, 32-byte names, and target-length values. Query parser supports at most 32 pairs.
- Malformed encoded route parameters produce `404` through ordinary route matching; malformed query encoding returns `QueryParseStatus.MalformedEncoding` to the handler.
- No automatic JSON/form body parser; `res.json(value)` accepts validated pre-serialized JSON text (see `docs/dx-design.md`), and the REST example uses URL-encoded forms and the existing query parser.
- `listen` blocks forever until accept fails and does not handle OS shutdown signals.
