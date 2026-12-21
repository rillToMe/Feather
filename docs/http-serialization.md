# Feather HTTP/1.1 Serialization

HTTP/1.1 message serialization for `HttpRequest` and `HttpResponse`. Implemented in `src/http.goose` and re-exported through `src/feather.goose`. Serialization writes into caller-provided byte buffers; serialization itself does not use TCP, routing, or middleware. The minimal TCP server in `docs/tcp-transport.md` calls it.

## Public API

```goose
fn serialize_request<B>(request: const HttpRequest&, out: B&) -> bool

fn serialize_response<B>(response: const HttpResponse&, out: B&) -> bool
fn serialize_response<B>(
    response: const HttpResponse&,
    version: HttpVersion,
    out: B&
) -> bool
fn serialize_response<B>(
    response: const HttpResponse&,
    method: HttpMethod,
    out: B&
) -> bool
fn serialize_response<B>(
    response: const HttpResponse&,
    method: HttpMethod,
    version: HttpVersion,
    out: B&
) -> bool

fn serialize_request_checked<B>(request: const HttpRequest&, out: B&) -> SerializeError
fn serialize_response_checked<B>(response: const HttpResponse&, out: B&) -> SerializeError
fn serialize_response_checked<B>(response: const HttpResponse&, version: HttpVersion, out: B&) -> SerializeError
fn serialize_response_checked<B>(response: const HttpResponse&, method: HttpMethod, out: B&) -> SerializeError
fn serialize_response_checked<B>(response: const HttpResponse&, method: HttpMethod, version: HttpVersion, out: B&) -> SerializeError
```

The `bool` overloads remain compatible and return `true` only for `SerializeError.Ok`. `serialize_*_checked` distinguish `InvalidHeader` from `BufferTooSmall`; see `docs/public-api.md`.

- `serialize_request` uses `request.method`, `request.target`, `request.version`, `request.headers`, and `request.body`.
- `serialize_response(response, out)` defaults to HTTP/1.1 and a non-HEAD request method.
- The `method` overload controls HEAD handling. Other methods do not change the body rules beyond status-based bodyless handling.
- The `version` overload controls the response status line (`HTTP/1.0` or `HTTP/1.1`).
- All functions return `true` on success and `false` when the output buffer has insufficient remaining capacity or a header name/value fails validation.
- `serialize_request` and `serialize_response` validate every caller-supplied header before writing any bytes. A response with an invalid header name or a CR/LF/control byte in a header value returns `false` and cannot emit a split response. Bypassing `add_header`/`set_header` by pushing directly into `.headers` does not bypass serializer validation.
- `B` must be a limited byte array: `u8[..k]` or runtime-capacity `u8[..]`. These types expose `.cap`, `.len`, `.append(...)`, and `.resize(...)`.

## Header validation

Serializers use the same rules as the header API:

- Names must be non-empty HTTP token bytes: ASCII letters, digits, and ``!#$%&'*+-.^_`|~``. Spaces, colons, CR, LF, NUL, and other separators/control bytes are rejected.
- Values allow HTAB (`0x09`), visible ASCII (`0x20`-`0x7E`), and obs-text (`0x80`-`0xFF`). CR (`0x0D`), LF (`0x0A`), NUL, and other control bytes are rejected.
- Empty header values are valid.
- Validation happens before the serializer touches `out`. Invalid headers leave existing output bytes unchanged and append nothing. This prevents response splitting even when a caller constructs `HttpHeader` values manually.

## Buffer contract

Serialization never truncates and never relies on the limited array capacity abort.

- Before every write, the serializer checks `bytes.len <= out.cap - out.len`.
- On failure, the output is restored to its original length with `out.resize(start)`. Existing bytes before `start` are preserved.
- On success, bytes are appended at `out.len`; callers may serialize into a buffer that already contains a prefix.
- Output capacity is chosen by the caller. There is no separate serialization buffer limit in Feather.
- Grow-only `u8[>..]` cannot be used as `out`: it has no `.cap`, and its `append` grows instead of reporting a fixed capacity failure.

Request/response field limits still apply: `HttpRequest.target` and `HttpRequest.body` are limited by `MAX_HTTP_TARGET_LEN` (2048) and `MAX_HTTP_BODY_LEN` (8192); `HttpResponse.body` is limited by `MAX_HTTP_BODY_LEN` (8192).

## Request wire format

```text
<METHOD> <target> <HTTP version>\r\n
<header-name>: <header-value>\r\n
...
Content-Length: <body-length>\r\n   (when applicable)
\r\n
<body bytes>
```

- Methods serialize as `GET`, `HEAD`, `POST`, `PUT`, `DELETE`, `CONNECT`, `OPTIONS`, `TRACE`, `PATCH`.
- Versions serialize as `HTTP/1.0` or `HTTP/1.1`.
- Headers are validated and written in insertion order as `name: value\r\n`.
- Any caller-supplied `Content-Length` header (matched ASCII case-insensitively) is omitted from its original position and replaced with one computed header.
- `Content-Length` is emitted when `request.body.len > 0` or when the caller already supplied a `Content-Length` header (in which case the emitted value is `request.body.len`, including `0`).
- A GET request with an empty body and no supplied `Content-Length` has no `Content-Length` header.
- The blank line `\r\n\r\n` ends the header section. A non-empty body is written immediately after it, byte-for-byte, with no encoding or text conversion.
- A request with an empty body writes no body bytes.

Example:

```text
GET /users HTTP/1.1\r\n
Host: localhost\r\n
Accept: application/json\r\n
\r\n
```

## Response wire format

```text
<HTTP version> <status> <reason phrase>\r\n
<header-name>: <header-value>\r\n
...
Content-Length: <length>\r\n       (when permitted)
\r\n
<body bytes>                        (when permitted)
```

- The status line uses the selected version, the decimal status code, and a reason phrase from `http_reason_phrase(status)`.
- Common status codes have standard reason phrases (`200 OK`, `201 Created`, `204 No Content`, `205 Reset Content`, `301 Moved Permanently`, `304 Not Modified`, `400 Bad Request`, `404 Not Found`, `500 Internal Server Error`, and others). Unmapped codes serialize as `Unknown`.
- Non-`Content-Length` headers are validated, then written in insertion order with `: ` and `\r\n`; values are preserved byte-for-byte.
- Invalid header names or values (including CR/LF injection attempts) cause serialization to return `false` before any output is written.
- Caller-supplied `Content-Length` headers are omitted and replaced with the computed value.
- `Content-Length` rules:
  - `1xx` and `204`: no `Content-Length` header and no body.
  - `205`: `Content-Length: 0` and no body.
  - `304`: `Content-Length` is `response.body.len` and no body is written.
  - `HEAD` requests: `Content-Length` is `response.body.len` and no body is written.
  - Other methods and statuses: `Content-Length` is `response.body.len` and the body is written byte-for-byte when non-empty.
- Empty bodies still emit `Content-Length: 0` where permitted.
- Binary bodies are written verbatim. Bytes `0` and `255` are preserved.

Example:

```text
HTTP/1.1 200 OK\r\n
Content-Type: text/plain\r\n
Content-Length: 5\r\n
\r\n
Hello
```

## Examples

```goose
import feather from "../src";

fn main() {
    var request = HttpRequest {
        method: HttpMethod.Get,
        target: "/users",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };

    add_header(request.headers, "Host", "localhost");
    add_header(request.headers, "Accept", "application/json");

    var request_bytes: u8[..256] = [];
    if !serialize_request(request, request_bytes) {
        print("Request buffer too small");
        return;
    }
    print(request_bytes);

    var response = new_response(200);
    set_header(response, "Content-Type", "text/plain");
    set_body(response, "Hello");

    var response_bytes: u8[..256] = [];
    if !serialize_response(response, response_bytes) {
        print("Response serialization failed: invalid header or buffer too small");
        return;
    }
    print(response_bytes);
}
```

Run the checked-in example and tests:

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
goose run examples/http_serialization.goose --cc $cc
goose run tests/http_serialization_test.goose --cc $cc
```

## Known limitations

- No response parser/deserializer yet.
- Header names and values are validated, but status codes are not range-validated; invalid status values are formatted as-is and receive `Unknown` unless mapped.
- `Content-Length` is computed from the in-memory body length; no chunked transfer encoding.
- Request serialization does not add `Host` or other required HTTP/1.1 headers automatically.
- Response serialization does not add `Date`, `Server`, or connection headers automatically.
- Grow-only output arrays are not supported because they have no capacity ceiling to check.
- Serialization only checks the output buffer capacity; it does not check whether the data stack can hold the body/target buffers (those are bounded by the existing primitive limits).
