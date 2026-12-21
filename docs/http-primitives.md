# Feather HTTP Primitives

Public API for HTTP methods, versions, headers, requests, responses, status classification, and response building. Implemented in `src/http.goose` and re-exported through `src/feather.goose`.

## Constants

```goose
let MAX_HTTP_TARGET_LEN = 2048;
let MAX_HTTP_BODY_LEN = 8192;
```

`HttpRequest.target`, `HttpRequest.body`, and `HttpResponse.body` are inline fixed-capacity limited arrays. The capacities are compile-time limits.

## Types

```goose
enum HttpMethod {
    Get, Head, Post, Put, Delete, Connect, Options, Trace, Patch
}

enum HttpVersion {
    Http10, Http11
}

struct HttpHeader {
    name: u8[],
    value: u8[]
}

enum HttpHeaderError {
    Ok,
    InvalidName,
    InvalidValue
}

enum SerializeError {
    Ok,
    BufferTooSmall,
    InvalidHeader
}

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
    headers: HttpHeader[>..]
}
```

`HttpRequest.headers` and `HttpResponse.headers` are grow-only resizable arrays of variable-size header records. They are sequential: iterate over them or use the header API; do not index them directly.

## Status classification

```goose
fn is_informational_status(status: i32) -> bool  // 100..=199
fn is_success_status(status: i32) -> bool        // 200..=299
fn is_redirect_status(status: i32) -> bool       // 300..=399
fn is_client_error_status(status: i32) -> bool   // 400..=499
fn is_server_error_status(status: i32) -> bool   // 500..=599
```

Status values are not range-validated by these functions or by the response builder; invalid values simply fail the range checks.

## Header API

```goose
fn validate_header_name(name: const u8[:]) -> HttpHeaderError
fn validate_header_value(value: const u8[:]) -> HttpHeaderError
fn validate_header(name: const u8[:], value: const u8[:]) -> HttpHeaderError
fn validate_headers(headers: const HttpHeader[>..]&) -> HttpHeaderError
fn validate_response_headers(response: const HttpResponse&) -> HttpHeaderError

fn add_header(headers: HttpHeader[>..]&, name: const u8[:], value: const u8[:]) -> HttpHeaderError
fn get_header(headers: HttpHeader[>..]&, name: const u8[:]) -> u8[:]
fn has_header(headers: HttpHeader[>..]&, name: const u8[:]) -> bool
fn remove_header(headers: HttpHeader[>..]&, name: const u8[:])
```

### Semantics

- Header names are matched ASCII case-insensitively (`A`-`Z` folded to `a`-`z`). Other bytes compare exactly.
- `add_header` validates the name and value, appends a new header, and copies the name/value bytes into owned `u8[]` fields. Duplicate names are allowed. On validation failure it returns `InvalidName` or `InvalidValue` and does not modify the header list.
- Header names must be non-empty HTTP token bytes: ASCII letters, digits, and ``!#$%&'*+-.^_`|~``. Spaces, colons, CR, LF, NUL, and other separators or control bytes are rejected with `HttpHeaderError.InvalidName`.
- Header values allow HTAB (`0x09`), visible ASCII (`0x20`-`0x7E`), and obs-text (`0x80`-`0xFF`). CR (`0x0D`), LF (`0x0A`), NUL, and other control bytes are rejected with `HttpHeaderError.InvalidValue`. Empty values are valid.
- `validate_header_name`, `validate_header_value`, `validate_header`, `validate_headers`, and `validate_response_headers` expose the same validation rules used by the builder and serializer.
- `get_header` returns the first matching header in insertion order, or an empty slice when no header matches.
- `has_header` reports whether any header matches, regardless of value length.
- `remove_header` removes every header whose name matches case-insensitively and preserves the order of the remaining headers.
- Empty values are valid and distinct from missing headers through `has_header`:
  - present empty value: `has_header(...) == true`, `get_header(...).len == 0`
  - missing header: `has_header(...) == false`, `get_header(...).len == 0`
- `get_header` returns a slice view into the stored header value. Its lifetime is tied to the headers array. The compiler rejects shrinking/removing headers while a live slice into them is still used.

`name` and `value` parameters are read-only slices (`const u8[:]`), so string literals, `u8[]`, `u8[..k]`, and `u8[>..]` all work without an implicit copy at the call site. The stored header fields remain owned `u8[]` values.

## Response builder API

```goose
fn new_response(status: i32) -> HttpResponse
fn set_status(response: HttpResponse&, status: i32)
fn set_body(response: HttpResponse&, body: const u8[:])
fn set_header(response: HttpResponse&, name: const u8[:], value: const u8[:]) -> HttpHeaderError
```

### Semantics

- `new_response(status)` constructs a response with the given status, an empty body, and no headers.
- `set_status` updates `response.status` in place.
- `set_body` clears the inline body buffer and appends a copy of `body`. It preserves the status and headers. If the new body exceeds `MAX_HTTP_BODY_LEN`, the limited array aborts at runtime.
- `set_header` validates the name and value first, then removes all existing headers matching `name` case-insensitively and appends the new header. This gives replace/set semantics and collapses duplicate names to one header. Other headers, the body, and the status are preserved. On validation failure it returns `InvalidName` or `InvalidValue` and leaves the response unchanged.
- `add_header(response.headers, ...)` remains available for appending duplicate headers deliberately. Callers may ignore the returned `HttpHeaderError` when using known-valid literals.

### Why the body is a fixed-capacity limited array

`HttpResponse` needs two dynamic pieces of state: mutable body bytes and a growable header list. In Goose v2026.6 an ordinary struct may have only one resizable field, and that field must be last. The header list is resizable (`HttpHeader[>..]`), so the body cannot also be resizable in the same ordinary struct.

The alternatives were rejected:

- `body: u8[]` is variable-class and frozen; `.clear()` is unavailable and the field cannot be reassigned after construction.
- `body: u8[>..]` as a resizable field conflicts with `headers: HttpHeader[>..]` because only the final field may be resizable.
- A `root struct` allows multiple resizable fields, but roots cannot be returned by value from `new_response(status)` or nested in other values.
- A variable-size body before the resizable header tail breaks passing `response.headers` to the header functions and breaks copying the response.
- A grow-shrink or runtime-capacity array is still variable/resizable class and has the same layout restriction.

`body: u8[..MAX_HTTP_BODY_LEN]` is fixed-size and inline, supports `clear()` and `append()` in place, keeps the struct's prefix fixed-size, and leaves `headers: HttpHeader[>..]` as the sole resizable final field. This makes `set_body`, `set_header`, `get_header(response.headers, ...)`, and whole-response copying all work with the verified compiler. `HttpRequest` uses the same layout for `target` and `body` for the same reason.

## HTTP/1.1 serialization

```goose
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

The checked variants return `SerializeError.InvalidHeader` for invalid headers, `SerializeError.BufferTooSmall` when capacity is insufficient, and `SerializeError.Ok` on success; output remains unchanged on failure. The legacy `bool` overloads return `false` for either failure reason.

Serialization writes wire bytes into a caller-provided limited byte buffer (`u8[..k]` or `u8[..]`). It computes `Content-Length`, uses CRLF delimiters, handles HEAD and bodyless statuses, and returns `false` without truncating or aborting when capacity is insufficient or a header name/value fails validation. Headers are validated before any bytes are written, so invalid headers never reach the output. On failure, output is restored to its original length. See `docs/http-serialization.md` for wire-format rules and examples.

## HTTP/1.1 request parser

```goose
enum ParseStatus { Ok, Incomplete, Error }

enum ParseError {
    NoError,
    MalformedLineEnding,
    MalformedRequestLine,
    UnsupportedMethod,
    UnsupportedVersion,
    TargetTooLong,
    MalformedHeader,
    InvalidHeaderName,
    InvalidHeaderValue,
    MissingHost,
    DuplicateHost,
    InvalidHost,
    InvalidContentLength,
    ContentLengthOverflow,
    ConflictingContentLength,
    BodyTooLarge,
    UnsupportedTransferEncoding,
    ConflictingFraming
}

struct ParseResult {
    status: ParseStatus,
    error: ParseError,
    consumed: i64
}

fn parse_request(input: const u8[:], request: HttpRequest&) -> ParseResult
```

`parse_request` parses one HTTP/1.1 or HTTP/1.0 request from a read-only byte slice into an existing `HttpRequest`. It returns `Ok` with the exact byte count consumed, `Incomplete` when more input is required, or `Error` with a specific `ParseError` for malformed, ambiguous, unsupported, or oversized input. It validates CRLF line endings, methods, versions, header names/values, `Host`, `Content-Length`, and rejects `Transfer-Encoding` and `Content-Length` plus `Transfer-Encoding` combinations. Extra bytes after the parsed request are left unconsumed. See `docs/http-parser.md` for full rules and security decisions.

## Examples

### Header handling

```goose
import feather from "../src";

fn main() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "Content-Type", "application/json");
    add_header(headers, "X-Empty", "");

    print("Content-Type: ", get_header(headers, "content-type"));
    print("Has empty: ", has_header(headers, "X-Empty"));
    print("Has missing: ", has_header(headers, "X-Missing"));
    print("Missing length: ", get_header(headers, "X-Missing").len);

    remove_header(headers, "CONTENT-TYPE");
    print("After removal: ", headers.len);
}
```

### Response builder

```goose
import feather from "../src";

fn main() {
    var response = new_response(200);

    set_header(response, "Content-Type", "application/json");
    set_body(response, "{\"message\":\"Hello Feather\"}");

    print(response.status, " ", response.body);
    print(get_header(response.headers, "content-type"));

    set_status(response, 201);
    set_body(response, "{\"message\":\"Updated\"}");
    set_header(response, "X-Version", "2");

    print(response.status, " ", response.body);
    print(get_header(response.headers, "x-version"));
}
```

## Known limitations

- Request targets are limited to `MAX_HTTP_TARGET_LEN` bytes and request/response bodies to `MAX_HTTP_BODY_LEN` bytes; exceeding a limited array capacity aborts at runtime. The parser checks lengths before appending and returns `TargetTooLong` / `BodyTooLarge` instead.
- Header names and values are validated by the header API, `validate_*` helpers, and both serializers. Directly pushing `HttpHeader` values bypasses builder validation, but `serialize_request` and `serialize_response` still reject invalid headers before writing output.
- Status codes are not range-validated.
- `HttpHeader[>..]` is a sequential array; direct indexing is not available. Use `get_header`, `has_header`, `remove_header`, or iterate over it.
- `remove_header` rebuilds the header list using explicit copies because Goose has no array `.remove()` operation.
- Serialize with `docs/http-serialization.md`; public API classification and cross-module error propagation are in `docs/public-api.md`. Feather also includes a configurable single-connection Windows TCP server and router documented in `docs/tcp-transport.md` and `docs/router.md`. No TLS, HTTP/2, concurrency, async runtime, or thread pool is implemented.
- No HTTP response parser/deserializer yet.
- The request parser supports `Content-Length` framing only; `Transfer-Encoding` and chunked encoding are rejected.
- Obs-fold header continuations are rejected by the parser.
- Serialization output capacity is chosen by the caller and must be a limited byte array (`u8[..k]` or `u8[..]`).

## Running checks and tests

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
goose check src/feather.goose
goose run tests/http_primitives_test.goose --cc $cc
goose run tests/http_serialization_test.goose --cc $cc
goose run tests/http_parser_test.goose --cc $cc
goose run tests/tcp_transport_test.goose --cc $cc
```

All example programs under `examples/` can also be run with `goose run <file> --cc $cc`. The package includes native TCP transport C, so `goose run` and `goose build` require a C compiler; `goose check` does not compile C. See `docs/tcp-transport.md` for the Windows/CLANG64 build commands.
