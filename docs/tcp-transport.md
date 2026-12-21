# Feather TCP Transport

Minimal Windows TCP transport and single-connection HTTP/1.1 server for Feather. The HTTP parser, request/response model, response builder, serialization, and server orchestration stay in Goose. C only performs Winsock socket operations.

## Scope

- Windows Winsock2 backend.
- Numeric IPv4 listeners: default loopback (`127.0.0.1`) and configurable bind address through `ServerConfig`; client connect helper remains loopback.
- Synchronous, blocking, one connection at a time.
- Configurable Winsock receive/send timeouts on connected sockets.
- Raw receive, send, half-close, and close operations.
- Minimal HTTP server that reads one request, parses it with `parse_request`, builds a basic response, serializes it with `serialize_response`, sends it, half-closes, best-effort drains unread request bytes, and closes the connection.

This transport and minimal server do not implement routing, middleware, TLS, HTTP/2, async runtime, thread pool, keep-alive, or pipelining. The router and middleware layer is documented in `docs/router.md`; it uses the same connection lifecycle through `handle_http_connection_with`.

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

The C-side transport test is built directly with CLANG64:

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
    FEATHER_TCP_ERROR_SEND_FAILED = -4,
    FEATHER_TCP_ERROR_INVALID_TIMEOUT = -6
};

#define FEATHER_TCP_DEFAULT_TIMEOUT_MS 5000u
```

The C header additionally declares `feather_tcp_listen_ipv4(address_host_order, port, out_handle, out_port, out_error)` for explicit IPv4 bind addresses. `feather_tcp_listen` delegates to the same implementation with `127.0.0.1`.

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
let TCP_ERROR_INVALID_TIMEOUT = -6;
let TCP_ERROR_TIMEOUT = 10060;
let TCP_DEFAULT_TIMEOUT_MS = 5000;

fn tcp_init(out_error: i64&) -> bool
fn tcp_cleanup(out_error: i64&) -> bool
fn tcp_listen(
    port: i32,
    out_handle: u64&,
    out_port: i32&,
    out_error: i64&
) -> bool
fn tcp_listen_ipv4(
    address: u32,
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
fn tcp_set_timeouts(
    handle: u64,
    recv_timeout_ms: i32,
    send_timeout_ms: i32,
    out_error: i64&
) -> bool
fn tcp_shutdown_send(handle: u64, out_error: i64&) -> bool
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

- Positive values are Winsock error codes from `WSAGetLastError` (or `WSAStartup` return codes). Examples: `WSAEADDRINUSE`, `WSAECONNRESET`, `WSAETIMEDOUT` (`TCP_ERROR_TIMEOUT == 10060`), `WSAENOTSOCK`.
- Negative values are Feather validation errors: invalid port (`-1`), zero handle (`-2`), invalid argument (`-3`), failed send progress (`-4`), or negative timeout (`-6`).

`tcp_recv` returns:

- `> 0`: number of bytes received.
- `0`: peer closed the connection cleanly; `out_error == 0`.
- `-1`: error; `out_error` holds the error code. A receive timeout returns `-1` with `out_error == 10060`.

`tcp_send` sends the entire slice or fails. It loops over partial `send` results, retries `WSAEINTR`, and returns `false` if an error occurs after any partial send, including `WSAETIMEDOUT`. It does not report how many bytes were sent before failure. An empty slice succeeds without a socket call.

### Timeouts and socket closure

`tcp_set_timeouts` sets Winsock `SO_RCVTIMEO` and `SO_SNDTIMEO` as `DWORD` milliseconds on a connected socket. Both values must be non-negative; `0` disables the corresponding timeout. Accepted and connected sockets receive a default 5000 ms receive and send timeout. Timeouts apply to individual `recv`/`send` calls, not to the whole request lifetime.

Winsock documents that after a send or receive timeout the connection state is indeterminate. The caller must close a timed-out socket instead of retrying it. The server closes the connection on any timeout. Listener sockets do not get an accept timeout; `SO_RCVTIMEO` does not interrupt blocking `accept`.

### Socket operations

- `tcp_init`: calls `WSAStartup(MAKEWORD(2, 2), ...)` and verifies Winsock 2.2. Pair every call with `tcp_cleanup`. Repeated balanced init/cleanup pairs are supported.
- `tcp_cleanup`: calls `WSACleanup`. Close all owned handles first; cleanup is only valid after owned sockets are closed.
- `tcp_listen`: binds `127.0.0.1`. Other IPv4 addresses use `tcp_listen_ipv4`, which takes host-order IPv4 bits (`0x7F000001` is `127.0.0.1`). Both create an IPv4 TCP socket, set `SO_EXCLUSIVEADDRUSE`, bind, call `listen`, and query the bound port with `getsockname`. Port `0` selects an ephemeral port and returns it through `out_port`. Ports outside `0..65535` fail with `TCP_ERROR_INVALID_PORT`. Bind, listen, or `getsockname` failures close the socket before returning and preserve the Winsock error code.
- `tcp_accept`: blocks until a connection arrives, retrying `WSAEINTR`. Returns a new connection handle with the default receive/send timeouts applied. If applying timeouts fails, the accepted socket is closed and no handle is returned. Accept failures preserve the Winsock error code and leave the listener open.
- `tcp_connect`: creates a loopback TCP client connection to `127.0.0.1:port`, applies the default receive/send timeouts, and returns a handle. It exists for tests and simple loopback clients. Port `0` and out-of-range ports are invalid. The connect call itself is blocking with no configurable timeout.
- `tcp_set_timeouts`: configures `SO_RCVTIMEO` and `SO_SNDTIMEO` on a handle. Zero handle fails with `TCP_ERROR_INVALID_HANDLE`; negative values fail with `TCP_ERROR_INVALID_TIMEOUT`. Winsock `setsockopt` failures preserve the Winsock error code.
- `tcp_shutdown_send`: calls `shutdown(handle, SD_SEND)`, sending a FIN after queued outbound data while leaving the socket open for draining inbound data. Retries `WSAEINTR`; shutdown failures preserve the Winsock error code. Zero handle fails with `TCP_ERROR_INVALID_HANDLE`.
- `tcp_recv`: reads into the caller's slice. Empty or null buffers fail with `TCP_ERROR_INVALID_ARGUMENT`. Retries `WSAEINTR`. Lengths larger than `INT_MAX` are capped per Winsock call.
- `tcp_send`: writes from the caller's slice. Retries `WSAEINTR` and loops until every byte is accepted or an error occurs.
- `tcp_close`: closes either a listener or a connection. Zero handle fails with `TCP_ERROR_INVALID_HANDLE`. The caller must close each handle exactly once and must not reuse a closed handle.

### Address reuse decision

On Windows, `SO_REUSEADDR` permits another socket to bind an address/port already in use, which enables port hijacking and is not appropriate for this server. `tcp_listen` instead sets `SO_EXCLUSIVEADDRUSE`, which rejects competing binds while still allowing a listener to rebind the same port immediately after the previous listener and accepted connections are closed. Rapid restart is covered by tests. If another process still owns the port, `bind` fails with `WSAEACCES`/`WSAEADDRINUSE` as expected.

## Minimal HTTP server API

Public configuration is documented in `docs/public-api.md`. Compatible defaults retain the original hello-server helpers:

```goose
let MAX_HTTP_REQUEST_LEN = 16384;
let MAX_HTTP_RESPONSE_LEN = 16384;
let SERVER_ERROR_RESPONSE_TOO_LARGE = -5;
let SERVER_ERROR_RESPONSE_INVALID = -7;

struct ServerConfig {
    bind_address: u8[..15],
    port: i32,
    recv_timeout_ms: i32,
    send_timeout_ms: i32,
    max_request_len: i64,
    max_response_len: i64
}

fn default_server_config() -> ServerConfig
fn validate_server_config(config: const ServerConfig&) -> ServerConfigError
fn write_hello_response(response: HttpResponse&)
fn build_hello_response() -> HttpResponse
fn parse_error_status(error: ParseError) -> i32
fn handle_http_connection_with<RespondF>(connection: u64, out_error: i64&) -> bool
fn handle_http_connection_config_with<RespondF>(connection: u64, config: const ServerConfig&, out_error: i64&) -> bool
fn handle_http_connection(connection: u64, out_error: i64&) -> bool
fn serve_http_once(listener: u64, out_error: i64&) -> bool
fn serve_http_once_config(listener: u64, config: const ServerConfig&, out_error: i64&) -> bool
```

`ServerConfig` defaults are `127.0.0.1:8080`, 5000 ms receive/send timeouts, and 16384-byte request/response limits. Request buffers and response serialization buffers use Goose runtime limited-array capacity bounded by those limits. `handle_http_connection_config_with` validates config before using the connection and closes the connection on invalid config. `serve_http_once_config` validates before accepting.

`handle_http_connection_with` accepts a compile-time response builder callable as `RespondF(request: HttpRequest&, response: HttpResponse&)`. It owns the connection lifecycle (receive, parse, timeout, error response, shutdown, drain, close) and calls `RespondF` only after a valid request parses. The default wrapper uses `default_server_config()`. The routed server uses the same config-aware helper.

### `write_hello_response` and `build_hello_response`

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

Takes ownership of `connection` and always closes it exactly once before returning.

1. Allocates a fixed `MAX_HTTP_REQUEST_LEN` byte receive buffer.
2. Receives bytes with the 5000 ms receive timeout and calls `parse_request` after each receive.
3. On `ParseStatus.Ok`, builds the hello response and serializes it with `serialize_response(response, request.method, out)`, so HEAD responses omit the body while keeping the computed `Content-Length`. Serialization validates response headers and rejects invalid headers without writing partial output.
4. Sends the response with `tcp_send` using the 5000 ms send timeout.
5. Calls `tcp_shutdown_send` to queue a FIN after any response bytes, then, when draining is needed, reads and discards unread request bytes up to `MAX_HTTP_DRAIN_LEN` (64 KiB), `MAX_HTTP_DRAIN_READS` (8 reads), with a 100 ms receive timeout per read. This is a bounded best-effort drain, not a promise to consume an arbitrarily large upload.
6. Closes the connection handle once with `tcp_close`.

If a receive fails or the peer disconnects before a complete request, the loop stops without sending a response. No response is attempted after a failed read. If a response send fails or times out, no second response is sent; the connection is closed because a timed-out Winsock socket is in an indeterminate state.

Return value:

- `true`: a complete HTTP response, including an error response, was sent.
- `false`: no response was sent (client disconnected before a complete request, receive error/timeout, send error, or response serialization failure).

`out_error` is `0` for normal responses, parse-error responses, and a clean client disconnect before a complete request. It is set for Winsock receive/send/close failures (including `TCP_ERROR_TIMEOUT == 10060` on receive or send timeout), to `SERVER_ERROR_RESPONSE_TOO_LARGE` when the serialized response exceeds `config.max_response_len`, and to `SERVER_ERROR_RESPONSE_INVALID` when response header validation fails. A close failure is reported only when no earlier error was recorded.

### `serve_http_once`

Accepts one connection from `listener`, handles it with `handle_http_connection`, and returns. It is synchronous and single-connection-at-a-time.

The accepted connection starts with the transport defaults (5000 ms) and `serve_http_once` explicitly sets `SERVER_RECV_TIMEOUT_MS` / `SERVER_SEND_TIMEOUT_MS`. If applying those timeouts fails, the connection is closed exactly once and `serve_http_once` returns `true` with the timeout setup error in `out_error`.

Return value:

- `true`: a connection was accepted and closed. `out_error` carries any connection handling error.
- `false`: accept failed; `out_error` carries the accept error and the listener remains open. `accept` itself remains blocking with no accept timeout.

A client disconnecting early does not stop the server loop; `serve_http_once` still returns `true` with `out_error == 0`. A client that connects and sends nothing is closed after the 5000 ms receive timeout with `out_error == 10060`.

### Parse error responses and graceful shutdown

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

After a parse-error or over-limit response, the server sends the response, calls `shutdown(SD_SEND)`, drains unread request bytes under the bounded budget described above, and closes the socket. This improves delivery of `413` responses when the client has already sent more data than the server read.

TCP reset remains unavoidable in some cases: if the client leaves more unread request bytes than the drain budget, keeps sending after the server stops draining, or the peer has already reset the connection, `closesocket` can cause a TCP reset and the peer may not receive the complete `413` response. The server never starts a response after a failed read; serialization finishes before the first send call, although `tcp_send` itself can still fail partway through on a broken connection. Clients should not rely on receiving `413` after sending an arbitrarily large body.

## Request buffer management

`handle_http_connection_with` (and its wrappers `handle_http_connection` and the routed server handler) owns one inline `u8[..MAX_HTTP_REQUEST_LEN]` buffer. It is resized to capacity with zero fill, then each receive targets the unused tail slice `input[received..MAX_HTTP_REQUEST_LEN]`. Received bytes are never appended beyond the fixed capacity. `parse_request` reads only `input[..received]`.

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

- Repeated Winsock init and cleanup pairs.
- Invalid listen and connect ports.
- Invalid timeout handles and negative timeout values.
- Receive timeout (`TCP_ERROR_TIMEOUT`) on a connected socket.
- Graceful send-side shutdown observed as EOF by the peer.
- Bind/listen and bind failure on an already bound port (`SO_EXCLUSIVEADDRUSE`).
- Connect, accept, receive, send, and close.
- Larger send/receive payload.
- Connection close and client disconnect behavior.
- End-to-end hello response through `serve_http_once`.
- Malformed request handling with `400 Bad Request`.
- Request buffer limit handling with `413 Content Too Large`.
- Oversized body declaration handling with `413 Content Too Large`.
- Oversized request with unread trailing bytes (`413` with bounded drain).
- Client disconnect before sending a request and mid-request.
- Rapid server restart on the same port.
- Accept failure after listener close.
- Invalid zero handles.

`tests/tcp_transport_c_test.c` covers the C transport directly:

- Partial sends across multiple calls and `WSAEINTR` retry.
- Failed send error propagation.
- Repeated init/cleanup.
- `tcp_shutdown_send` validation and peer EOF.
- Timeout validation and real receive timeout (`WSAETIMEDOUT`).
- Real send timeout (`WSAETIMEDOUT`) when the peer stops reading.
- Client disconnect during response (hard reset observed by `tcp_send`).
- Explicit `feather_tcp_listen_ipv4` validation and loopback accept/connect.

`tests/api_test.goose` covers `ServerConfig` defaults/validation, `serialize_*_checked`, configured request/response limits, invalid-response mapping, configured timeouts, and invalid config errors from `listen_config` / `serve_routed_once_config`.

`tests/http_primitives_test.goose` and `tests/http_serialization_test.goose` cover header-name validation, CR/LF injection rejection, and direct-header bypass attempts.

## Security decisions

- Default listener bind and client connect remain loopback (`127.0.0.1`). Explicit numeric IPv4 listener bind is available through `ServerConfig`; binding non-loopback is an explicit deployment choice.
- Listener uses `SO_EXCLUSIVEADDRUSE` instead of `SO_REUSEADDR` to prevent port hijacking.
- Bound received request bytes with a fixed-size buffer.
- Check target, body, and total request limits before writing.
- Validate handles (`0` rejected) and buffers before socket calls.
- Apply default and configurable Winsock receive/send timeouts; close timed-out connections because Winsock state is indeterminate after timeout.
- Half-close with `shutdown(SD_SEND)`, best-effort drain unread request data, then close exactly once.
- No dynamic allocations in C and no hidden ownership.
- C does not retain Goose slices or pointers after a call returns.
- One request per connection; connection is closed after the response.
- Parser rejects malformed framing, conflicting `Content-Length`, `Transfer-Encoding`, and invalid header bytes before a response is built.
- Response serialization rejects invalid header names and CR/LF/control bytes in header values before writing output, preventing response splitting.
- No mutable global C state; Winsock lifecycle is explicit and cleanup is called only after owned sockets are closed.

## Known limitations

- Windows/Winsock only. No POSIX backend.
- Numeric IPv4 bind addresses only; no IPv6, DNS, or hostnames. Default bind is loopback. `tcp_connect` remains a loopback-only test/simple-client helper.
- Synchronous blocking I/O. Connected sockets have 5000 ms default receive/send timeouts, but `accept` on the listener has no timeout and blocks until a client connects. Timeouts are per `recv`/`send` call, not total request deadlines.
- Single connection at a time. No async runtime, thread pool, or concurrency.
- One request per connection. No keep-alive or pipelined request loop.
- No TLS, HTTP/2, concurrency, or POSIX backend; routing and middleware live in `docs/router.md`.
- Request and response buffer limits are configurable through `ServerConfig` within compile-time ceilings (`16384` bytes each). Defaults equal the ceilings.
- The graceful drain after an over-limit or parse-error response is best effort and bounded to 64 KiB or 8 reads with a 100 ms timeout per read. If the client leaves more unread data, keeps sending, or resets the connection, `closesocket` can still produce a TCP reset and the client may not receive the complete `413` response.
- `SO_REUSEADDR` is intentionally not set on Windows because it permits competing binds to an in-use port. `SO_EXCLUSIVEADDRUSE` is set instead; rapid restart after closing the listener works, but binding fails if another socket still owns the port.
- `tcp_send` returns only success/failure; after a partial send failure, the caller does not learn how many bytes were sent.
- `tcp_connect` is a loopback test/simple-client helper, not a general HTTP client, and its connect call is blocking without a configurable timeout.
- The example server has no signal handling; stop it by terminating the process.
- If a client sends a valid request plus extra bytes in the same receive, the server treats the request as complete and discards remaining bytes only through the bounded drain; it does not implement keep-alive or pipelining.
