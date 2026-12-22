# Feather

Experimental HTTP/1.1 framework written primarily in Goose with a small C Winsock transport backend. Includes validated HTTP primitives, serialization, request parsing, deterministic routing, middleware, configurable server settings including a total request-reading deadline, and a timeout-bounded single-connection loopback-capable server.

## Tested compatibility

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
```

Only this Goose compiler and Windows Winsock2 are tested. Compatibility with other Goose versions or platforms is not claimed.

## Import pattern

Feather's package root is `src/`. Use one entry-point import:

```goose
import feather from "../src";
import std;

fn main() {
    var app: Router<MyHandler, MyMiddleware> = new_router<MyHandler, MyMiddleware>();
    assert(app.get("/", MyHandler.Home) == RouterError.Ok);
}
```

Goose has no privacy or re-export syntax. The entry imports `http`, `router`, `server`, `tcp`, `app`, and `facade`; non-namespaced declarations are visible without qualification, facade declarations use the `feather::` namespace, and low-level transport/internal helper declarations are classified in `docs/public-api.md`. Do not rely on internal declarations.

The additive facade provides `feather::create<H, M>()` and `Request`/`Response` wrappers while keeping the existing enum dispatcher and raw HTTP/router APIs. See `docs/request-response.md`.

## Layout

```text
feather/
├── src/
│   ├── feather.goose       # single package entry point
│   ├── feather.build       # native transport build sidecar
│   ├── facade.goose        # namespace feather facade: create, Request/Response wrappers
│   ├── http.goose          # HTTP primitives, headers, parser, serializer, checked errors
│   ├── router.goose        # route patterns, precedence, params, query parser, middleware types
│   ├── app.goose           # dispatch, middleware lifecycle, configured routed server loop
│   ├── server.goose        # ServerConfig, bounded connection lifecycle, hello server
│   ├── tcp.goose           # Goose FFI transport declarations and error constants
│   ├── tcp_transport.c     # Winsock socket backend only
│   └── tcp_transport.h     # C ABI declarations
├── examples/               # runnable Goose examples, including rest_api.goose
├── tests/                  # assert-based Goose, C, and curl integration tests
├── docs/
│   ├── public-api.md       # API classification, ServerConfig, import and error contracts
│   ├── architecture.md     # layers, dispatch flow, transport boundary, ownership
│   ├── request-response.md # Request/Response facade ownership and dispatcher integration
│   ├── router.md
│   ├── http-primitives.md
│   ├── http-parser.md
│   ├── http-serialization.md
│   ├── tcp-transport.md
│   └── goose-findings.md
└── README.md
```

## Run

From PowerShell in the repository root:

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'

goose check src/feather.goose
goose run tests/http_primitives_test.goose --cc $cc
goose run tests/http_serialization_test.goose --cc $cc
goose run tests/http_parser_test.goose --cc $cc
goose run tests/tcp_transport_test.goose --cc $cc
goose run tests/router_test.goose --cc $cc
goose run tests/api_test.goose --cc $cc
goose run tests/request_response_test.goose --cc $cc
goose run examples/response_builder.goose --cc $cc
goose run examples/http_serialization.goose --cc $cc
goose run examples/http_primitives.goose --cc $cc
goose run examples/http_headers.goose --cc $cc
goose run examples/header_remove.goose --cc $cc
goose run examples/header_lookup.goose --cc $cc
goose run examples/header_empty_value.goose --cc $cc
goose run examples/header_case_insensitive.goose --cc $cc
goose run examples/array_operations.goose --cc $cc
goose build examples/tcp_hello_server.goose --cc $cc
goose build examples/routed_server.goose --cc $cc
goose build examples/rest_api.goose --cc $cc
goose build examples/facade_server.goose --cc $cc
.\examples\rest_api.exe 8080
```

Curl integration tests:

```powershell
goose build tests/router_curl_server.goose --cc $cc
.\tests\router_curl_integration.ps1
.\tests\rest_api_curl_integration.ps1
.\tests\facade_curl_integration.ps1
```

Server reliability integration test (slow clients, total request deadline, request/response limits, parse/serialization cleanup):

```powershell
goose check tests/reliability_server.goose
goose build tests/reliability_server.goose --cc $cc
.\tests\server_reliability_integration.ps1
```

The script uses port `18083`, starts the built server itself, and stops it when finished.

C-side transport test (partial send, failed send, timeouts, absolute receive deadline, shutdown, disconnect, repeated init/cleanup, IPv4 listen):

```powershell
& $cc -std=c11 -O2 -Wall -Wextra -Werror `
    tests/tcp_transport_c_test.c -lws2_32 -o tests/tcp_transport_c_test.exe
.\tests\tcp_transport_c_test.exe
```

## Highlights

- Deterministic routing: static segments outrank parameters, duplicate shapes are rejected, trailing slash is significant, encoded separators cannot alter segmentation.
- Additive `feather` facade: `feather::create<H, M>()`, borrowed `Request` accessors, checked mutating `Response` methods, caller-owned query scratch, and dispatcher copy-in/copy-out integration; existing raw types and enum dispatcher remain unchanged.
- Automatic `OPTIONS` with `Allow`; explicit `OPTIONS` route overrides; `HEAD` falls back to `GET`; correct `404` versus `405`.
- Enum-tag middleware with Before/After lifecycle and documented error response behavior.
- Safe query parser with `%HH` decoding, `+` as space, repeated-key ordering, valueless keys, and malformed-escape reporting.
- `ServerConfig` for bind address, port, receive/send timeouts, total request-reading deadline, max request size, and max response size. Defaults: `127.0.0.1:8080`, 5000 ms socket timeouts and request deadline, 16384-byte request/response ceilings.
- Slow-client hardening: one absolute monotonic request deadline covers request line, headers, and body across all receives; progress does not extend it. Silent, incomplete, trickling, and disconnecting clients are closed cleanly without response, and the next connection is served normally.
- Checked serialization and bounded buffers: `serialize_*_checked` distinguishes invalid headers from output-buffer limits; serializer failures send zero bytes. `413` is returned when the request buffer fills without a complete request.
- Typed errors plus preserved transport diagnostics: invalid config maps to negative `SERVER_ERROR_*` codes (including `SERVER_ERROR_INVALID_REQUEST_TIMEOUT = -13`), while Winsock codes such as `TCP_ERROR_TIMEOUT == 10060` are preserved through `out_error`.
- Cleanup lifecycle: accepted sockets are shut down, optionally drained within fixed bounds (64 KiB / 8 reads / 100 ms per read) when needed, and closed exactly once on success, parse error, timeout, disconnect, serialization failure, and send failure. Repeated Winsock init/cleanup is supported.

See `docs/public-api.md` for the full public API classification, `docs/request-response.md` for facade ownership and dispatcher integration, `docs/tcp-transport.md` for timeout/deadline and cleanup details, and `docs/architecture.md` for internals. `examples/rest_api.goose` is a complete in-memory REST example with GET/POST/PUT/DELETE users, query filtering, middleware, and framework 404/405 behavior. `examples/facade_server.goose` demonstrates the Request/Response facade with the existing enum dispatcher and named handlers.

## Verified scope and unverified behavior

Verified on Windows Winsock2 loopback with the toolchain listed above: Goose checks and suites, C transport tests under `-Wall -Wextra -Werror`, router/REST/facade curl integration, and the server reliability integration script. Timing assertions have generous bounds and depend on host scheduling.

Unverified or out of scope: POSIX and other Winsock versions; non-loopback network conditions; total handler/middleware runtime or aggregate response-send duration (the request deadline covers reception only; socket send timeout is per send call); blocking `accept` timeout; signal-driven shutdown; deterministic `WSAEINTR`/mid-write server-path injection (failed-send loop and peer-reset behavior are tested directly in C). Timeout expiry closes without a `408` response. Setting `request_timeout_ms = 0` disables the total deadline, and `recv_timeout_ms = 0` disables the per-receive timeout; both `0` leave blocking receive.
