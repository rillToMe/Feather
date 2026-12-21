# Feather

Experimental HTTP framework written primarily in Goose, with a small C Winsock transport backend. Includes validated HTTP/1.1 serialization, a router and middleware foundation, and a timeout-bounded, single-connection loopback server.

## Layout

```text
feather/
├── src/
│   ├── feather.goose       # package entry point
│   ├── feather.build       # native transport build sidecar
│   ├── http.goose          # HTTP primitives, response builder, serialization, parser
│   ├── router.goose        # route patterns, parameters, matching, middleware types
│   ├── app.goose           # request dispatch, middleware phases, routed server loop
│   ├── tcp.goose           # Goose FFI transport declarations
│   ├── tcp_transport.c     # Winsock socket backend
│   ├── tcp_transport.h     # C ABI declarations
│   └── server.goose        # request buffer, parser/serializer orchestration, minimal server
├── examples/               # runnable Goose examples
├── tests/                  # assert-based Goose and C tests
├── docs/
│   ├── goose-findings.md
│   ├── http-parser.md
│   ├── http-primitives.md
│   ├── http-serialization.md
│   ├── router.md
│   └── tcp-transport.md
└── README.md
```

## Requirements

- Goose v2026.6 or compatible compiler on `PATH`.
- Windows with Winsock2.
- MSYS2 CLANG64 C compiler for the native transport. On this machine: `E:\Tools\msys2\clang64\bin\clang.exe`. Do not mix MSYS2 environments.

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
goose build tests/router_curl_server.goose --cc $cc
.\tests\router_curl_integration.ps1
goose run examples/response_builder.goose --cc $cc
goose run examples/http_serialization.goose --cc $cc
goose build examples/tcp_hello_server.goose --cc $cc
goose build examples/routed_server.goose --cc $cc
.\examples\routed_server.exe 8080
```

C-side transport test (partial send, receive/send timeouts, shutdown, disconnect, repeated init/cleanup):

```powershell
& 'E:\Tools\msys2\clang64\bin\clang.exe' -std=c11 -O2 -Wall -Wextra -Werror `
    tests/tcp_transport_c_test.c -lws2_32 -o tests/tcp_transport_c_test.exe
.\tests\tcp_transport_c_test.exe
```

See `docs/http-primitives.md` for the HTTP public API, `docs/http-serialization.md` for HTTP/1.1 serialization, `docs/http-parser.md` for HTTP/1.1 request parsing, `docs/router.md` for routing and middleware, `docs/tcp-transport.md` for the TCP transport and minimal server, and `docs/goose-findings.md` for verified Goose language/FFI behavior and limitations.
