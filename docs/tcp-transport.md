# Feather TCP Transport

Minimal Windows TCP transport and single-connection HTTP/1.1 server for Feather. The HTTP parser, request/response model, response builder, serialization, and server orchestration stay in Goose. C only performs Winsock socket operations.

## Scope

- Windows Winsock2 backend.
- Loopback (`127.0.0.1`) listeners and connections.
- Synchronous, blocking, one connection at a time.
- Raw receive and send operations.
- Minimal HTTP server that reads one request, parses it with `parse_request`, builds a basic response, serializes it with `serialize_response`, sends it, and closes the connection.

No routing, middleware, TLS, HTTP/2, async runtime, thread pool, keep-alive, or pipelining are implemented.

## Files

```text
src/feather.build      native sidecar: tcp_transport.c and ws2_32
src/tcp_transport.h    C ABI declarations and slice/error definitions
src/tcp_transport.c    Winsock implementation
src/tcp.goose          Goose FFI declarations and error constants
src/server.goose       request buffer, parser/serializer orchestration, minimal server
examples/tcp_hello_server.goose
tests/tcp_transport_test.goose
tests/tcp_transport_c_test.c
```

## Requirements and build

Use Goose v2026.6 and the MSYS2 CLANG64 C compiler. Do not mix MSYS2 environments.

Verified versions on this machine:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
```

`src/feather.build` tells Goose to compile `tcp_transport.c` and link `ws2_32` on Windows. `goose run` builds the package C into a shared library loaded by the in-process run. `goose build` compiles and links it into the executable.

From the repository root in PowerShell:

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'

goose check src/feather.goose
goose run tests/tcp_transport_test.goose --cc $cc
goose build examples/tcp_hello_server.goose --cc $cc
.\examples\tcp_hello_server.exe 8080
```

The same compiler can be selected with the environment variable:

```powershell
$env:GOOSE_CC = 'E:\Tools\msys2\clang64\bin\clang.exe'
goose run tests/tcp_transport_test.goose
```

The C-side partial-send test is built directly with CLANG64:

```powershell
& 'E:\Tools\msys2\clang64\bin\clang.exe' -std=c11 -O2 -Wall -Wextra -Werror `
    tests/tcp_transport_c_test.c -lws2_32 -o tests/tcp_transport_c_test.exe
.\tests\tcp_transport_c_test.exe
```

`goose run` also accepts program arguments after `--`:

```powershell
goose run examples/tcp_hello_server.goose --cc $cc -- 8080
```

On this machine the default compiler on `PATH` is a different MSYS2 environment (`ucrt64`). Always pass `--cc` pointing at CLANG64, or set `GOOSE_CC`, to avoid mixing toolchains.

## C ABI contract

`src/tcp_transport.h` declares the functions called through Goose `extern fn` bindings. The symbols use the `feather_tcp_` prefix.

```c
typedef struct {
    uint8_t *data;
    int64_t len;
} feather_tcp_slice_u8;

enum {
    FEATHER_TCP_ERROR_NONE = 0,
    FEATHER_TCP_ERROR_INVALID_PORT = -1,
    FEATHER_TCP_ERROR_INVALID_HANDLE = -2,
    FEATHER_TCP_ERROR_INVALID_ARGUMENT = -3,
    FEATHER_TCP_ERROR_SEND_FAILED = -4
};
```

Mapping between Goose and C:

| Goose type | C type | Notes |
| --- | --- | --- |
| `bool` | `uint8_t` | `1` true, `0` false |
| `i32` | `int32_t` | port and bound-port values |
| `i64` | `int64_t` | byte counts, error codes |
| `u64` | `uint64_t` | opaque nonzero handle |
| `T&` | `T *` | writable out parameter |
| `const u8[:]` | `feather_tcp_slice_u8` | borrowed bytes, read only |
| `u8[:]` | `feather_tcp_slice_u8` | borrowed bytes, writable for receive |

The slice struct layout matches Goose's generated `u8[:]` slice (`{ data, len }`). Slices are borrowed for the duration of the call only. C does not retain slice pointers and performs no heap allocation.

Handles are opaque nonzero tokens, not pointers. C encodes a Winsock `SOCKET` as `SOCKET + 1`; handle `0` is always invalid. The caller owns each handle and must release it with `tcp_close`. A closed handle must not be reused. Close all handles before `tcp_cleanup`.

The backend has no mutable global C state. Winsock initialization is process-wide through `WSAStartup`/`WSACleanup`, owned explicitly by the caller.

## Goose transport API

```goose
let TCP_ERROR_NONE = 0;
let TCP_ERROR_INVALID_PORT = -1;
let TCP_ERROR_INVALID_HANDLE = -2;
let TCP_ERROR_INVALID_ARGUMENT = -3;
let TCP_ERROR_SEND_FAILED = -4;

fn tcp_init(out_error: i64&) -> bool
fn tcp_cleanup(out_error: i64&) -> bool
fn tcp_listen(
    port: i32,
    out_handle: u64&,
    out_port: i32&,
    out_error: i64&
) -> bool
fn tcp_accept(
    listener: u64,
    out_handle: u64&,
    out_error: i64&
) -> bool
fn tcp_connect(
    port: i32,
    out_handle: u64&,
    out_error: i64&
) -> bool
fn tcp_recv(
    connection: u64,
    buffer: u8[:],
    out_error: i64&
) -> i64
fn tcp_send(
    connection: u64,
    data: const u8[:],
    out_error: i64&
) -> bool
fn tcp_close(handle: u64, out_error: i64&) -> bool
```

These are declared as `extern fn` bindings with explicit C symbols such as `= "feather_tcp_init"`.

### Error behavior

Every function sets `out_error` to `0` on success and to a nonzero value on failure:

- Positive values are Winsock error codes from `WSAGetLastError` (or `WSAStartup` return codes). Examples: `WSAEADDRINUSE`, `WSAECONNRESET`, `WSAENOTSOCK`.
- Negative values are Feather validation errors: invalid port (`-1`), zero handle (`-2`), invalid argument (`-3`), or failed send progress (`-4`).

`tcp_recv` returns:

- `> 0`: number of bytes received.
- `0`: peer closed the connection cleanly; `out_error == 0`.
- `-1`: error; `out_error` holds the error code.

`tcp_send` sends the entire slice or fails. It loops over partial `send` results, retries `WSAEINTR`, and returns `false` if an error occurs after any partial send. It does not report how many bytes were sent before failure. An empty slice succeeds without a socket call.

### Socket operations

- `tcp_init`: calls `WSAStartup(MAKEWORD(2, 2), ...)` and verifies Winsock 2.2. Pair every call with `tcp_cleanup`.
- `tcp_cleanup`: calls `WSACleanup`. Close all handles first.
- `tcp_listen`: creates an IPv4 TCP socket, binds `127.0.0.1`, calls `listen`, and queries the bound port with `getsockname`. Port `0` selects an ephemeral port and returns it through `out_port`. Ports outside `0..65535` fail with `TCP_ERROR_INVALID_PORT`. Bind or listen failures close the socket before returning and preserve the Winsock error code.
- `tcp_accept`: blocks until a connection arrives, retrying `WSAEINTR`. Returns a new connection handle. Accept failures preserve the Winsock error code and leave the listener open.
- `tcp_connect`: creates a loopback TCP client connection to `127.0.0.1:port`. It exists for tests and simple loopback clients. Port `0` and out-of-range ports are invalid.
- `tcp_recv`: reads into the caller's slice. Empty or null buffers fail with `TCP_ERROR_INVALID_ARGUMENT`. Retries `WSAEINTR`. Lengths larger than `INT_MAX` are capped per Winsock call.
- `tcp_send`: writes from the caller's slice. Retries `WSAEINTR` and loops until every byte is accepted or an error occurs.
- `tcp_close`: closes either a listener or a connection. Zero handle fails with `TCP_ERROR_INVALID_HANDLE`.

## Minimal HTTP server API

```goose
let MAX_HTTP_REQUEST_LEN = 16384;
let MAX_HTTP_RESPONSE_LEN = 16384;
let SERVER_ERROR_RESPONSE_TOO_LARGE = -5;

fn build_hello_response() -> HttpResponse
fn handle_http_connection(connection: u64, out_error: i64&) -> bool
fn serve_http_once(listener: u64, out_error: i64&) -> bool
```

### `build_hello_response`

Builds the fixed basic response using the existing response API:

```text
HTTP/1.1 200 OK
Content-Type: text/plain
Connection: close
Content-Length: 19

Hello from Feather!
```

The response body is `Hello from Feather!`.

### `handle_http_connection`

Takes ownership of `connection` and always closes it before returning.

1. Allocates a fixed `MAX_HTTP_REQUEST_LEN` byte receive buffer.
2. Receives bytes and calls `parse_request` after each receive.
3. On `ParseStatus.Ok`, builds the hello response and serializes it with `serialize_response(response, request.method, out)`, so HEAD responses omit the body while keeping the computed `Content-Length`.
4. Sends the response with `tcp_send`.
5. Closes the connection.

Return value:

- `true`: a complete HTTP response, including an error response, was sent.
- `false`: no response was sent (client disconnected before a complete request, receive error, send error, or response serialization failure).

`out_error` is `0` for normal responses, parse-error responses, and a clean client disconnect before a complete request. It is set for Winsock receive/send/close failures and to `SERVER_ERROR_RESPONSE_TOO_LARGE` when the response does not fit `MAX_HTTP_RESPONSE_LEN`.

### `serve_http_once`

Accepts one connection from `listener`, handles it with `handle_http_connection`, and returns. It is synchronous and single-connection-at-a-time.

Return value:

- `true`: a connection was accepted and closed. `out_error` carries any connection handling error.
- `false`: accept failed; `out_error` carries the accept error and the listener remains open.

A client disconnecting early does not stop the server loop; `serve_http_once` still returns `true` with `out_error == 0`.

### Parse error responses

The server maps parser failures to HTTP status codes and closes the connection:

| Parser result | Response status |
| --- | --- |
| `ParseError.TargetTooLong` | `414 URI Too Long` |
| `ParseError.BodyTooLarge` | `413 Content Too Large` |
| `ParseError.UnsupportedMethod` | `501 Not Implemented` |
| `ParseError.UnsupportedVersion` | `505 HTTP Version Not Supported` |
| `ParseError.UnsupportedTransferEncoding` | `501 Not Implemented` |
| Other parse errors | `400 Bad Request` |
| Incomplete request after filling `MAX_HTTP_REQUEST_LEN` | `413 Content Too Large` |

Error responses use `Content-Type: text/plain`, `Connection: close`, and the status reason phrase as the body.

## Request buffer management

`handle_http_connection` owns one inline `u8[..MAX_HTTP_REQUEST_LEN]` buffer. It is resized to capacity with zero fill, then each receive targets the unused tail slice `input[received..MAX_HTTP_REQUEST_LEN]`. Received bytes are never appended beyond the fixed capacity. `parse_request` reads only `input[..received]`.

The parser still enforces its own target and body limits (`MAX_HTTP_TARGET_LEN = 2048`, `MAX_HTTP_BODY_LEN = 8192`). The server buffer limit bounds total request-line plus header plus body bytes.

## Example server

`examples/tcp_hello_server.goose`:

1. Parses an optional port argument, default `8080`. Port `0` selects an ephemeral port.
2. Initializes Winsock.
3. Binds and listens on `127.0.0.1`.
4. Prints the bound port and flushes stdout.
5. Loops calling `serve_http_once` one connection at a time.
6. Closes the listener and cleans up Winsock if the loop exits.

Run the built executable and verify with curl:

```powershell
.\examples\tcp_hello_server.exe 18080
```

```text
curl.exe -sS -i http://127.0.0.1:18080/
```

Expected response:

```text
HTTP/1.1 200 OK
Content-Type: text/plain
Connection: close
Content-Length: 19

Hello from Feather!
```

## Tests

`tests/tcp_transport_test.goose` covers:

- Winsock init and cleanup.
- Invalid listen and connect ports.
- Bind/listen and bind failure on an already bound port.
- Connect, accept, receive, send, and close.
- Larger send/receive payload.
- Connection close and client disconnect behavior.
- End-to-end hello response through `serve_http_once`.
- Malformed request handling with `400 Bad Request`.
- Request buffer limit handling with `413 Content Too Large`.
- Oversized body declaration handling with `413 Content Too Large`.
- Client disconnect before sending a request.
- Accept failure after listener close.
- Invalid zero handles.

`tests/tcp_transport_c_test.c` covers the C send loop directly with a deterministic fake sender:

- Partial sends across multiple calls.
- `WSAEINTR` retry.
- Failed send error propagation.

## Security decisions

- Bind and connect only to `127.0.0.1`; no external interface exposure.
- Bound received request bytes with a fixed-size buffer.
- Check target, body, and total request limits before writing.
- Validate handles (`0` rejected) and buffers before socket calls.
- No dynamic allocations in C and no hidden ownership.
- C does not retain Goose slices or pointers after a call returns.
- One request per connection; connection is closed after the response.
- Parser rejects malformed framing, conflicting `Content-Length`, `Transfer-Encoding`, and invalid header bytes before a response is built.
- No mutable global C state; Winsock lifecycle is explicit.

## Known limitations

- Windows/Winsock only. No POSIX backend.
- Loopback only. No configurable bind address, IPv6, or DNS.
- Synchronous blocking I/O. No timeouts, so a connected client that never sends a complete request can block the server indefinitely.
- Single connection at a time. No async runtime, thread pool, or concurrency.
- One request per connection. No keep-alive or pipelined request loop.
- No TLS, HTTP/2, routing, or middleware.
- Request and response buffer limits are compile-time constants (`16384` bytes each).
- No graceful drain after an over-limit request. If the client still has unread request bytes when the server closes, TCP may reset the connection instead of delivering the `413` response cleanly.
- `SO_REUSEADDR` is not set; restarting a listener on the same port can fail if the port is still in use.
- `tcp_send` returns only success/failure; after a partial send failure, the caller does not learn how many bytes were sent.
- `tcp_connect` is a loopback test/simple-client helper, not a general HTTP client.
- The example server has no signal handling; stop it by terminating the process.
- Response serialization still does not validate arbitrary caller-supplied header bytes for CR/LF injection. The built-in hello/error responses use fixed headers.
