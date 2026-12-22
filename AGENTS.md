# Feather Repository Agent Guide

Instructions for coding agents working in this repository. Use this file with `README.md` and `PRD.md`. The current source, checked-in tests, and compiler behavior are the authority for what exists. Do not repeat milestone claims as facts without checking them.

## Project identity

- Feather is an experimental, sequential HTTP/1.1 framework written primarily in Goose with a small C Winsock2 transport backend.
- Goose owns HTTP types, validation, parsing, serialization, routing, middleware, configuration, server loops, deadlines, and cleanup decisions.
- C is restricted to Windows socket operations and data movement. Do not move HTTP parsing, routing, middleware, policy, or allocations into C.
- The tested target is Goose v2026.6 with Windows Winsock2 on loopback. Do not claim compatibility with other Goose versions, operating systems, or network conditions.
- The package entry point is `src/feather.goose`. Applications import `feather` from `src/` and should not depend on internals.
- `src/feather.build` is the native build sidecar: it compiles `src/tcp_transport.c` and links `ws2_32` on Windows. There are no external package dependencies, package manager files, or concurrency runtime.

## Architecture and responsibilities

| Module | Responsibility | Boundary |
| --- | --- | --- |
| `src/feather.goose` | Package entry point; imports `http`, `router`, `tcp`, `server`, `app`, and `facade`. | No logic. Goose has no privacy or re-export syntax, so public/experimental/internal status is documented in `docs/public-api.md`. |
| `src/facade.goose` | Namespace `feather` facade: `create<H, M>`, borrowed `Request` accessors, by-value `Response` methods and construction/commit helpers. | Wraps existing HTTP/router types; no parallel router/server; dispatcher and middleware remain enum-tag based. |
| `src/http.goose` | HTTP methods, versions, requests/responses, headers, status checks, response builder, request parser, serialization. | No sockets, routing, or middleware. Serialization writes to caller buffers; parsing reads slices. |
| `src/router.goose` | Route storage/validation, deterministic matching, route params, query parsing, framework 404/405/OPTIONS response builders. | No I/O or handler execution. Stored handlers/middleware are tags, not function values. |
| `src/app.goose` | Middleware dispatch lifecycle, routed connection adapter, routed serve/listen loops, Winsock init/listen/cleanup ownership for `listen_config`. | Delegates connection receive/parse/cleanup to `src/server.goose`; no socket FFI directly except through `tcp` and server helpers. |
| `src/server.goose` | `ServerConfig` validation, bounded request/response buffers, request receive loop and total deadline, parse-error mapping, response send, bounded drain, shutdown/close lifecycle, hello server helpers. | Owns accepted-connection handling and closes every accepted connection exactly once. |
| `src/tcp.goose` | Goose `extern fn` transport bindings and transport error constants. | Declarations only; no HTTP policy. |
| `src/tcp_transport.c` / `.h` | Winsock init/cleanup, IPv4 bind/listen/accept/connect, socket timeouts, monotonic clock, `select`-based receive deadline, send loop, half-close, close. | Socket lifecycle and byte movement only. No dynamic allocation, retained Goose slices/pointers, HTTP logic, or mutable global state. |

Supporting documentation:

- `README.md`: overview, tested toolchain, run/test commands, highlights, verified scope.
- `PRD.md`: product requirements, status classification, limitations, roadmap boundaries.
- `docs/public-api.md`: stable, experimental, and internal declaration classification; `ServerConfig` and error contracts.
- `docs/architecture.md`: layers, dispatch flow, ownership, timeout/cleanup lifecycle.
- `docs/request-response.md`: Request/Response facade ownership, query scratch, error semantics, dispatcher integration, and deferred JSON scope.
- `docs/tcp-transport.md`: C ABI, transport API, connection lifecycle, request deadline, reliability tests, limitations.
- `docs/router.md`, `docs/http-primitives.md`, `docs/http-parser.md`, `docs/http-serialization.md`: subsystem contracts.
- `docs/goose-findings.md`: verified Goose compiler behavior and probes.
- `docs/concurrency-design.md`: verified Goose concurrency and FFI limits, architecture alternatives, ownership/resource model, and unapproved future direction.

When documentation and behavior conflict, inspect the source and tests, then leave the repository consistent. Do not invent APIs or guarantees.

## Development environment

Verified on this machine:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
```

- Use PowerShell from the repository root.
- Set the CLANG64 compiler explicitly; do not rely on another MSYS2 environment on `PATH`:

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
```

- `goose run` and `goose build` need a C compiler because Feather includes native transport code; pass `--cc $cc` or set `GOOSE_CC`.
- `goose check` typechecks Goose and does not compile the C transport.
- The C transport test compiles `tests/tcp_transport_c_test.c` directly with `-Wall -Wextra -Werror`. The file includes `src/tcp_transport.c` and supplies deterministic send stubs.
- Integration scripts start and stop their own servers. Their ports are `18081` (router), `18082` (REST example), `18083` (reliability server), and `18084` (facade example). Free those ports before running them.
- Generated `.exe` files are build artifacts. Remove them before finishing a task; do not commit them.

## Build, test, and validation commands

Run from the repository root in PowerShell:

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
```

Check all Goose files:

```powershell
$root = (Get-Location).Path
Get-ChildItem -Path src,tests,examples -Recurse -Filter *.goose | ForEach-Object {
    $rel = $_.FullName.Substring($root.Length + 1)
    goose check $rel
    if ($LASTEXITCODE -ne 0) { throw "goose check failed: $rel" }
}
```

Run all Goose test suites:

```powershell
goose run tests/http_primitives_test.goose --cc $cc
goose run tests/http_serialization_test.goose --cc $cc
goose run tests/http_parser_test.goose --cc $cc
goose run tests/tcp_transport_test.goose --cc $cc
goose run tests/router_test.goose --cc $cc
goose run tests/api_test.goose --cc $cc
goose run tests/request_response_test.goose --cc $cc
```

Run the non-server examples:

```powershell
goose run examples/response_builder.goose --cc $cc
goose run examples/http_serialization.goose --cc $cc
goose run examples/http_primitives.goose --cc $cc
goose run examples/http_headers.goose --cc $cc
goose run examples/header_remove.goose --cc $cc
goose run examples/header_lookup.goose --cc $cc
goose run examples/header_empty_value.goose --cc $cc
goose run examples/header_case_insensitive.goose --cc $cc
goose run examples/array_operations.goose --cc $cc
```

Build server examples and integration test servers:

```powershell
goose build examples/tcp_hello_server.goose --cc $cc
goose build examples/routed_server.goose --cc $cc
goose build examples/rest_api.goose --cc $cc
goose build examples/facade_server.goose --cc $cc
goose build tests/router_curl_server.goose --cc $cc
goose build tests/reliability_server.goose --cc $cc
```

Run the C transport test, then the curl/reliability integration tests:

```powershell
& $cc -std=c11 -O2 -Wall -Wextra -Werror tests/tcp_transport_c_test.c -lws2_32 -o tests/tcp_transport_c_test.exe
.\tests\tcp_transport_c_test.exe
.\tests\router_curl_integration.ps1
.\tests\rest_api_curl_integration.ps1
.\tests\facade_curl_integration.ps1
.\tests\server_reliability_integration.ps1
```

Finish with:

```powershell
git diff --check
```

Every validation claim must come from running the command. The reliability integration script asserts wall-clock bounds; slow host scheduling can still add variance. Do not weaken assertions just to hide a real regression.

## Coding rules

- Never invent Goose syntax or library APIs. Probe uncertain language constructs with the installed compiler (`goose check` or a small isolated program) and record useful findings in `docs/goose-findings.md`. Do not assume features from other systems languages exist in Goose.
- Follow the verified Goose restrictions:
  - Structs and enums are plain data; there are no methods or `impl` blocks.
  - Function values are compile-time generic arguments. They cannot be stored in variables, struct fields, arrays, or returned. Use enum tags plus dispatcher function values, as router/middleware does.
  - In an ordinary struct, only the final field may be resizable. Keep fixed-size prefixes fixed; use `u8[..k]` for inline bounded buffers and avoid adding variable-size prefixes.
  - Sequential resizable arrays (`HttpHeader[>..]`, `Route<H>[>..]`) cannot be indexed directly; iterate or use the existing APIs. Do not assume `.remove()` exists.
  - Limited arrays abort if appended/resized past capacity. Validate lengths/capacities before appending when the failure is caller-visible, and preserve the documented serializer failure behavior.
- Preserve Goose-native API design and compatibility:
  - Keep the single `import feather from "../src";` entry point.
  - Preserve supported wrappers (legacy `bool` serializers, `listen(port, ...)`) unless an explicit breaking change is approved.
  - Prefer additive APIs. A new `ServerConfig` field should have a default if existing struct literals must keep compiling.
  - Classify every visible declaration as public, experimental, or internal in `docs/public-api.md`; Goose cannot enforce privacy itself.
- Respect ownership and lifetimes:
  - Copy slices that must outlive their owner (`str(...)` or explicit copy). Returned header/route/query slices are borrowed for the owner's lifetime.
  - Never retain Goose slices, references, or pointers in C after a call returns.
  - C performs no heap allocation and keeps no mutable global state. Caller owns Winsock init/cleanup and every opaque handle.
  - Close each listener/connection handle exactly once and never reuse it. Close all handles before `tcp_cleanup`.
  - On any accepted connection, every path must close exactly once. Preserve earlier `out_error` values; do not let shutdown/drain/close cleanup mask the primary error.
- Validate at trust boundaries before mutating state or writing output:
  - Configuration, parser input, header names/values, and serializer output capacity must be checked before use.
  - Serializer failures must not truncate or leave partial bytes.
  - Timeout/deadline expiry or failed receive must not attempt a response. Winsock connection state is indeterminate after timeout, so close instead of retrying.
  - Keep the total request deadline separate from per-receive/send socket timeouts. Receiving progress must never extend the total request-reading deadline.
  - Keep drain bounded and best-effort; do not promise `413` delivery after arbitrarily large unread input.
- Keep code style consistent with surrounding files. Add comments only for non-obvious reasons, invariants, or constraints the code cannot show; do not add restating or decorative comments.
- Do not silently add dependencies, C HTTP logic, or platform APIs outside the documented scope.

## Workflow

1. Inspect existing code, callers, tests, and docs before editing. Read the ownership/lifecycle path and identify every caller that a signature or semantic change reaches.
2. Confirm the scope. Make the smallest complete change that satisfies the task, including tests, callers, and docs. If the task crosses a scope restriction below, stop and require an explicit architectural decision.
3. Implement incrementally and preserve unrelated uncommitted work.
4. Add or update tests for every new behavior and relevant failure path. For Goose tests use `assert`; for C transport use the strict compiler flags; for integration tests synchronize readiness rather than adding arbitrary sleeps.
5. Update the affected documentation and `docs/public-api.md` when APIs or guarantees change. State actual guarantees and unverified behavior.
6. Run the relevant checks first, then the complete validation commands above when the change can affect the framework.
7. Remove generated `.exe` files, review `git status` and `git diff --check`, and report actual results, API changes, and remaining limitations.
8. Never create a Git commit unless the user explicitly requests one. Never discard or reset unrelated user changes.

## Scope restrictions

Do not silently introduce any of the following; each requires an explicit architectural decision and updated requirements/tests/docs:

- Concurrency, threads, async runtime, or a thread pool.
  - Verified Goose limits: workers have copied stack/global state with no shared mutable memory, locks, or atomics; `thread_fn` cannot be generic; `export fn` is initial-thread only and C-native threads must not call Goose. Follow `docs/concurrency-design.md` for any proposal.
- HTTP keep-alive or pipelining.
- TLS.
- HTTP/2.
- POSIX or non-Windows transport support.
- External dependencies or package managers.

Also treat scope-expanding protocol/transport changes (accept timeouts, signal-driven graceful shutdown, response parsing, chunked transfer encoding, IPv6/DNS, aggregate handler/send deadlines, or public network hardening) as explicit design decisions rather than incidental additions.
