# Feather

Experimental HTTP/1.1 framework written primarily in Goose with a small C Winsock transport backend. Includes validated HTTP primitives, serialization, request parsing, deterministic routing, middleware, configurable server settings including a total request-reading deadline, a timeout-bounded single-connection loopback-capable server, an external build-time source generator for named handler registration, and a Feather CLI that orchestrates generation, checking, building, and running.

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
├── tools/
│   ├── feather-generator/  # external build-time generator, tests, and examples
│   └── feather-cli/        # check/build/run/generate orchestration, installer, tests
├── benchmarks/            # isolated benchmark/stress harness, servers, loadgen, raw results
├── docs/
│   ├── public-api.md       # API classification, ServerConfig, import and error contracts
│   ├── architecture.md     # layers, dispatch flow, transport boundary, ownership
│   ├── request-response.md # Request/Response facade ownership, JSON helper, dispatcher integration
│   ├── dx-design.md        # Milestone 17 API audit, final API design, capability classification
│   ├── generator.md        # source generator command, subset, output, sidecar handling
│   ├── cli.md              # Feather CLI commands, compiler discovery, sidecar, recovery, exit codes
│   ├── production-readiness.md # Milestone 16 audit findings, fixes, limitations
│   ├── benchmarking.md     # Milestone 18 benchmark infrastructure, methodology, artifacts
│   ├── stress-testing.md   # Milestone 18 volume stress, protocol probes, soak results
│   ├── performance-analysis.md # Milestone 18 measurements, bottlenecks, memory, limitations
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
goose build examples/facade_server.goose --cc $cc

# Generator-based examples use the Feather CLI:
.\tools\feather-cli\feather.cmd check examples/simple_server.goose
.\tools\feather-cli\feather.cmd check examples/request_response.goose
.\tools\feather-cli\feather.cmd check examples/server_config.goose
.\tools\feather-cli\feather.cmd check examples/rest_api.goose
.\tools\feather-cli\feather.cmd build examples/simple_server.goose --cc $cc
.\tools\feather-cli\feather.cmd build examples/request_response.goose --cc $cc
.\tools\feather-cli\feather.cmd build examples/server_config.goose --cc $cc
.\tools\feather-cli\feather.cmd build examples/rest_api.goose --cc $cc
.\examples\rest_api.exe 18082
```

Curl integration tests:

```powershell
goose build tests/router_curl_server.goose --cc $cc
.\tests\router_curl_integration.ps1
.\tests\rest_api_curl_integration.ps1
.\tests\facade_curl_integration.ps1
.\tests\dx_examples_curl_integration.ps1
```

Server reliability integration test (slow clients, total request deadline, request/response limits, parse/serialization cleanup):

```powershell
goose check tests/reliability_server.goose
goose build tests/reliability_server.goose --cc $cc
.\tests\server_reliability_integration.ps1
```

The script uses port `18083`, starts the built server itself, and stops it when finished.

Generator tests (PowerShell 7; external build-time tool, no runtime dependency):

```powershell
pwsh -NoProfile -File tools/feather-generator/tests/run-unit-tests.ps1
pwsh -NoProfile -File tools/feather-generator/tests/run-integration-tests.ps1 -Cc $cc
```

The generator is invoked separately as `.\tools\feather-generator\feather.cmd generate app.goose`; compile the generated root with `goose build app.generated.goose`. Direct `goose build app.goose` does not invoke generation. The integration script uses port `18085` and cleans its temporary project and executables.

Feather CLI (development invocation; see `docs/cli.md` for installation):

```powershell
.\tools\feather-cli\feather.cmd --help
.\tools\feather-cli\feather.cmd check app.goose --cc $cc
.\tools\feather-cli\feather.cmd build app.goose --cc $cc
.\tools\feather-cli\feather.cmd run app.goose --cc $cc -- --port 8080
.\tools\feather-cli\feather.cmd generate app.goose
```

CLI tests:

```powershell
pwsh -NoProfile -File tools/feather-cli/tests/run-unit-tests.ps1
pwsh -NoProfile -File tools/feather-cli/tests/run-integration-tests.ps1 -Cc $cc
```

The CLI integration script uses ports `18086` (run termination) and `18087` (stale recovery server) and cleans temporary projects and executables. `feather build`/`feather run`/`feather check` orchestrate the existing generator and Goose; direct `goose build app.goose` still does not run generation. Supported Goose version: verified and enforced `v2026.6`; other versions are rejected with actionable errors. Bare `import feather;` is unsupported with Goose v2026.6; use `import feather from "<path to src>";`.

C-side transport test (partial send, failed send, timeouts, absolute receive deadline, shutdown, disconnect, repeated init/cleanup, IPv4 listen):

```powershell
& $cc -std=c11 -O2 -Wall -Wextra -Werror `
    tests/tcp_transport_c_test.c -lws2_32 -o tests/tcp_transport_c_test.exe
.\tests\tcp_transport_c_test.exe
```

## Benchmark and stress runs

Milestone 18 benchmark infrastructure lives under `benchmarks/` and does not affect the production runtime. It covers parser/serializer/router/facade microbenchmarks, production server concurrency 1-256, fixed-response native C and raw Goose baselines, the isolated experimental event loop, client/server process memory, stress waves/protocol probes/request volumes, and soak runs. Ports `18200`-`18203` must be free during benchmark runs.

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'

.\benchmarks\scripts\build-all.ps1
pwsh -NoProfile -File benchmarks\scripts\run-all.ps1 -RunId 20261222-full

# Include a five-minute soak.
pwsh -NoProfile -File benchmarks\scripts\run-all.ps1 -RunId 20261222-full `
    -IncludeSoak -SoakMinutes 5 -SoakSliceSeconds 10 -SoakConcurrency 16
```

Results are written under `benchmarks/results/<run-id>/`; compiled executables are cleanup artifacts. The preserved official run is `benchmarks/results/20261222-full/` (2,074,238-request five-minute soak included). See `docs/benchmarking.md` for methodology and metrics, `docs/stress-testing.md` for stress/soak results and skipped targets, and `docs/performance-analysis.md` for measured throughput, latency, memory, and bottleneck evidence. All numbers are same-host Windows loopback snapshots, not production SLAs; the official run was client-process limited, the 1M volume stress target recorded 2 failures out of 1,000,000 requests, and 15/30/60-minute soaks were skipped for session time budget.

## Highlights

- Deterministic routing: static segments outrank parameters, duplicate shapes are rejected, trailing slash is significant, encoded separators cannot alter segmentation.
- Additive `feather` facade: `feather::create<H, M>()`, borrowed `Request` accessors, checked mutating `Response` methods (`status`, `header`, `content_type`, `send`, and validated pre-serialized `json`), caller-owned query scratch, and dispatcher copy-in/copy-out integration; existing raw types and enum dispatcher remain unchanged.
- Developer experience helpers: `set_server_bind_address` validates before mutating, and `server_config_error_message`/`server_error_message` describe configuration and startup errors. `res.json(value)` validates complete JSON syntax with the Goose standard library before mutation. See `docs/dx-design.md`.
- External source generator: `feather generate app.goose` discovers direct route and optional named middleware registrations, emits deterministic enum/dispatcher code using the existing facade/router/server, transforms a separate root while preserving original line numbers, preserves root `.build` sidecars, and supports `app.listen_config(config, error)`. Invalid paths, duplicate route shapes, unsupported route methods, and wrong-arity startup calls are rejected with source-located diagnostics; direct `goose build app.goose` remains unchanged.
- Feather CLI: `feather check/build/run` wrap the existing generator and invoke Goose as an external process with preserved argument boundaries, Goose v2026.6 version detection, unique staging workspaces with owner metadata and stale recovery, `.build` sidecar/C/linker preservation, runtime argument forwarding after `--`, non-zero exit-code propagation, and safe ordered cleanup on success, failure, and application termination. `feather generate` preserves the existing generator behavior. See `docs/cli.md`.
- Milestone 18 benchmark and stress evidence: reproducible microbenchmarks, server concurrency/baseline/memory suites, connection waves, protocol probes, 10k-1M volume stress, and mixed-workload soak with machine-readable raw results under `benchmarks/results/20261222-full/`. Production server memory stayed flat (~5.05 MiB working set / ~10.89 MiB commit) across measured loads, and zero failures occurred in server benchmark suites, 10k/100k/500k volume stress, protocol probes, and the five-minute soak; the 1M target had 2 failures/timeouts and the single-host loadgen was the apparent bottleneck. See `docs/benchmarking.md`, `docs/stress-testing.md`, and `docs/performance-analysis.md`.
- Automatic `OPTIONS` with `Allow`; explicit `OPTIONS` route overrides; `HEAD` falls back to `GET`; correct `404` versus `405`.
- Enum-tag middleware with Before/After lifecycle and documented error response behavior.
- Safe query parser with `%HH` decoding, `+` as space, repeated-key ordering, valueless keys, and malformed-escape reporting.
- `ServerConfig` for bind address, port, receive/send timeouts, total request-reading deadline, max request size, and max response size. Defaults: `127.0.0.1:8080`, 5000 ms socket timeouts and request deadline, 16384-byte request/response ceilings.
- Slow-client hardening: one absolute monotonic request deadline covers request line, headers, and body across all receives; progress does not extend it. Silent, incomplete, trickling, and disconnecting clients are closed cleanly without response, and the next connection is served normally.
- Checked serialization and bounded buffers: `serialize_*_checked` distinguishes invalid headers from output-buffer limits; serializer failures send zero bytes. `413` is returned when the request buffer fills without a complete request.
- Typed errors plus preserved transport diagnostics: invalid config maps to negative `SERVER_ERROR_*` codes (including `SERVER_ERROR_INVALID_REQUEST_TIMEOUT = -13`), while Winsock codes such as `TCP_ERROR_TIMEOUT == 10060` are preserved through `out_error`.
- Cleanup lifecycle: accepted sockets are shut down, optionally drained within fixed bounds (64 KiB / 8 reads / 100 ms per read) when needed, and closed exactly once on success, parse error, timeout, disconnect, serialization failure, and send failure. Repeated Winsock init/cleanup is supported.

See `docs/public-api.md` for the full public API classification, `docs/request-response.md` for facade ownership, JSON, and dispatcher integration, `docs/dx-design.md` for the Milestone 17 API audit and design, `docs/generator.md` for the generated-source workflow, `docs/cli.md` for the Feather CLI workflow and installation, `docs/production-readiness.md` for the Milestone 16 audit and limitations, `docs/benchmarking.md` for benchmark methodology, `docs/stress-testing.md` for stress/soak results, `docs/performance-analysis.md` for measured performance evidence, `docs/tcp-transport.md` for timeout/deadline and cleanup details, and `docs/architecture.md` for internals. `examples/simple_server.goose`, `examples/request_response.goose`, `examples/server_config.goose`, and `examples/rest_api.goose` are generator-based applications; `examples/rest_api.goose` is a complete in-memory REST example with GET/POST/PUT/DELETE users, query filtering, middleware, JSON responses, and framework 404/405 behavior. `examples/facade_server.goose` demonstrates the raw Request/Response facade with an explicit enum dispatcher, and `tools/feather-generator/examples/basic_app.goose` demonstrates named handler registration without manual enums/dispatchers.

## Verified scope and unverified behavior

Verified on Windows Winsock2 loopback with the toolchain listed above: Goose checks and suites, C transport tests under `-Wall -Wextra -Werror`, router/REST/facade curl integration, the DX example curl integration script, the server reliability integration script, generator unit/integration tests covering Goose check/run/build, `listen_config`, route diagnostics, and curl, and Feather CLI unit/integration tests covering real Goose check/build, executable execution, sidecars, paths with spaces/special characters, concurrent builds, compiler version rejection, hard-kill stale workspace recovery, active workspace protection, cleanup-failure exit-code preservation, and installation outside the repository. Milestone 18 benchmark and stress runs under `benchmarks/results/20261222-full/` record same-host loopback measurements with raw JSON and no production SLA; see the benchmark documents for method, successes, failures, noise, and skipped soak targets. Timing assertions have generous bounds and depend on host scheduling. Console Ctrl+C keystroke handling is not automated; run termination, hard-kill recovery, and cleanup failure behavior are tested. Only Goose v2026.6 is verified; bare `import feather;` is verified unsupported (use explicit package source path).

Unverified or out of scope: POSIX and other Winsock versions; non-loopback network conditions; multi-host or multi-client load generation; production throughput/latency SLAs; long-duration 15/30/60-minute soak stability; total handler/middleware runtime or aggregate response-send duration (the request deadline covers reception only; socket send timeout is per send call); blocking `accept` timeout; signal-driven shutdown; deterministic `WSAEINTR`/mid-write server-path injection (failed-send loop and peer-reset behavior are tested directly in C). Timeout expiry closes without a `408` response. Setting `request_timeout_ms = 0` disables the total deadline, and `recv_timeout_ms = 0` disables the per-receive timeout; both `0` leave blocking receive.
