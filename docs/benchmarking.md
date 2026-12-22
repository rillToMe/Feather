# Feather Benchmarking

Milestone 18 benchmark infrastructure and the official `20261222-full` measurement run. Benchmarks and stress workloads are isolated under `benchmarks/`; they do not change production source, public API, limits, or server architecture.

All numbers in this document and in `docs/performance-analysis.md` are same-host Windows loopback snapshots on the recorded machine. They are not production SLAs, capacity guarantees, or claims about other compilers, operating systems, networks, or hardware.

## Environment and official run metadata

Official run: `benchmarks/results/20261222-full/`

| Field | Recorded value |
| --- | --- |
| Run timestamp (UTC) | `2026-12-22T15:47:04.5928537Z` |
| Goose | `v2026.6` (runtime `7dae532b125a`) |
| Compiler | `E:\Tools\msys2\clang64\bin\clang.exe`, `clang version 23.1.8` (MSYS2 CLANG64) |
| PowerShell | `7.6.6` |
| OS | Microsoft Windows 11 Home Single Language, `10.0.26300`, 64-bit |
| CPU | 12th Gen Intel Core i5-12450HX, 8 physical cores, 12 logical processors, 2400 MHz max clock |
| RAM | 29,758,447,616 bytes (27.71 GiB) total, 11.14 GiB available at run start |
| Network scope | Same-host Windows loopback only |
| Git commit | `9c3cd25dfb807cbf0d0be94694f66b502233e36b`, working tree dirty |
| Build flags | Goose default `goose build --cc` (native sidecars compiled by Goose); C loadgen and native baseline `-std=c11 -O2 -Wall -Wextra -Werror` |
| Ports | Production `18200`, native baseline `18201`, Goose raw baseline `18202`, event loop `18203` |
| Configuration file | `benchmarks/config/benchmark-config.json` |

Every suite JSON copies this metadata and records its suite timestamp, parameters, warm-up counts, request or operation counts, per-repetition runs, success/failure counts, latency, throughput, and separate client/server process samples.

## Artifact layout

```text
benchmarks/
├── common/
│   ├── BenchSupport.ps1       # metadata, process sampling, loadgen runner, stats
│   ├── BenchServerRunner.ps1  # scenario repetitions, verification, summaries
│   ├── bench_native.c         # QPC timer + int64 sort for microbenchmarks
│   ├── common.goose           # FFI declarations for bench_native.c
│   └── common.build
├── config/benchmark-config.json
├── parser/parser_bench.goose
├── serializer/serializer_bench.goose
├── router/router_bench.goose
├── facade/facade_bench.goose
├── server/bench_server.goose
├── baseline/native_server.c
├── baseline/goose_server.goose
├── loadgen/loadgen.c
├── scripts/
│   ├── build-all.ps1
│   ├── run-all.ps1
│   ├── run-microbenchmarks.ps1
│   ├── run-server-benchmarks.ps1
│   ├── run-event-loop-benchmarks.ps1
│   ├── run-memory-benchmarks.ps1
│   ├── run-stress-scenarios.ps1
│   ├── run-stress-volume.ps1
│   └── run-soak.ps1
└── results/
    └── 20261222-full/         # kept raw results (intentional artifacts)
```

The `20261222-full` directory contains:

| File | Contents |
| --- | --- |
| `metadata.json` | Environment, build configuration, benchmark config, commit state |
| `parser.json`, `serializer.json`, `router.json`, `facade.json` | Microbenchmark cases, five repetitions each, summaries, process memory |
| `microbenchmarks.csv` | Flat medians/min/max/spread for microbenchmark metrics |
| `server.json` | Production server concurrency sweep and workload scenarios, five repetitions each |
| `baseline.json` | Native C and raw Goose baseline server runs, five repetitions each |
| `event-loop.json` | Experimental event-loop runs, five repetitions each |
| `memory.json` | Idle snapshots and process-memory scenarios, three repetitions each |
| `stress-scenarios.json` | Connection waves and protocol probes |
| `stress-volume.json` | 10k, 100k, 500k, and 1M request targets and skipped list |
| `soak-5m.json` | Five-minute mixed-workload soak result, slices, and memory series |

Generated executables are not intentional artifacts and are removed after validation.

## Reproduce

From the repository root in PowerShell 7:

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'

.\benchmarks\scripts\build-all.ps1

Get-Content benchmarks\config\benchmark-config.json

# Run all non-soak suites under one run id.
pwsh -NoProfile -File benchmarks\scripts\run-all.ps1 -RunId 20261222-full

# Include a five-minute soak.
pwsh -NoProfile -File benchmarks\scripts\run-all.ps1 -RunId 20261222-full `
    -IncludeSoak -SoakMinutes 5 -SoakSliceSeconds 10 -SoakConcurrency 16
```

Individual suites can be rerun against an existing run id:

```powershell
pwsh -NoProfile -File benchmarks\scripts\run-microbenchmarks.ps1 -RunId 20261222-full -Repetitions 5
pwsh -NoProfile -File benchmarks\scripts\run-server-benchmarks.ps1 -RunId 20261222-full -Repetitions 5
pwsh -NoProfile -File benchmarks\scripts\run-event-loop-benchmarks.ps1 -RunId 20261222-full -Repetitions 5
pwsh -NoProfile -File benchmarks\scripts\run-memory-benchmarks.ps1 -RunId 20261222-full -Repetitions 3
pwsh -NoProfile -File benchmarks\scripts\run-stress-scenarios.ps1 -RunId 20261222-full
pwsh -NoProfile -File benchmarks\scripts\run-stress-volume.ps1 -RunId 20261222-full -Concurrency 8
pwsh -NoProfile -File benchmarks\scripts\run-soak.ps1 -RunId 20261222-full -Minutes 5 -SliceSeconds 10 -Concurrency 16
```

`build-all.ps1` compiles the C loadgen and native baseline with strict warnings, then builds the Goose microbenchmarks, production benchmark server, Goose raw baseline, and experimental event-loop server with Goose `--cc`. Ports `18200`-`18203` must be free. PowerShell array parameters are safer through `pwsh -Command` than through `-File` when overriding defaults such as stress volume targets.

## Suite methodology

### Load generator and verification

`benchmarks/loadgen/loadgen.c` is a standalone strict-C single-threaded non-blocking client using Winsock `WSAPoll`. It uses one request per TCP connection and supports request-count, duration, and warm-up modes. A latency reservoir captures up to 1,000,000 samples per phase.

Each connection uses a blocking loopback connect and sends the complete request while still blocking, then switches to non-blocking receive/send handling. This avoids the earlier Winsock loopback deferred-connect delay and the Windows `fd_set` 64-socket limit.

Loadgen reports attempted, completed, successful, HTTP errors, connection failures, timeouts, protocol failures, bytes sent/received, elapsed time, throughput, average/percentile/max latency, and maximum active connections. It exits `0` for clean runs and `3` for workload failures so stress failures are retained in JSON instead of discarded. The PowerShell runners throw only for unexpected loadgen exits.

Server runs validate response status and complete `Content-Length` framing. Server runners verify:

- `failure_count` = HTTP errors + connection failures + timeouts + protocol failures;
- `max_active_connections == connections` (`concurrency_verified`) for every repetition;
- `warmup_ok` from loadgen for every repetition;
- client and server processes are sampled separately for CPU time and memory.

The client bottleneck flag is a heuristic: client one-core CPU `>= 80%` over the process wall time (`client_bottleneck_suspected`). It is not by itself proof of a bottleneck; it is combined with server CPU, process throughput, and baseline behavior in `docs/performance-analysis.md`.

### Microbenchmarks

Each microbenchmark executable runs inside Goose and links only its package sidecar plus `benchmarks/common/bench_native.c` (QPC timer and `int64` sort via C). Five repetitions are recorded for every case.

| Suite | Cases | Operations per repetition | Internal warm-up | Latency samples |
| --- | --- | --- | --- | --- |
| Parser | 16 (`minimal_get` through invalid/oversized inputs) | 100,000 | 10,000 operations before timing | 2,000 per repetition |
| Serializer | 16 response/request cases including capacity/invalid-header failures | 50,000 | 10,000 operations | 2,000 |
| Router | 11 route matching/query/middleware/framework cases | 50,000 | 10,000 | 2,000 |
| Facade | 6 request accessor/query/response/text/JSON/commit cases | 50,000 | 10,000 | 2,000 |

Each case validates its expected parser status or outcome before timing, counts successes/rejections/handled outcomes, and records process memory. Reported latency percentiles include QPC call overhead and show about 100 ns granularity on this host; throughput (`ops/sec`, `bytes/sec`) is the primary comparison. Location of each sample: suite JSON `cases[].runs[]` and `cases[].summary`.

### Production server

`benchmarks/server/bench_server.goose` uses the normal Feather router/facade and `serve_routed_once_config` with default server limits and timeouts. It exposes `/plain`, `/json`, `/users/:id`, `POST /echo`, and `GET /search` with one no-op middleware.

- Warm-up: 500 requests per repetition before the measured 5,000 requests; each repetition starts a fresh server process.
- Concurrency sweep: `GET /plain` at connections `1, 2, 4, 8, 16, 32, 64, 128, 256`.
- Workload scenarios at concurrency 16: `/json`, 8 extra request headers on `/json`, parameter route, query route, and echo with 64, 1024, and 4096-byte bodies.
- Each scenario has 5 measured repetitions.
- Because the production server is sequential and one request is used per connection, higher client concurrency measures admission/queueing and backlog behavior, not parallel handler execution.

Sampling: PowerShell reads Win32 `K32GetProcessMemoryInfo` and process CPU time every 25 ms. Idle snapshot is taken after readiness before load; cumulative peaks cover the server lifetime for that repetition.

### Baseline servers

Two fixed-response baselines run the same concurrency sweep and loadgen parameters:

- `benchmarks/baseline/native_server.c`: strict-C Winsock server that reads request headers into an 8 KB buffer and sends a fixed `200 OK` response.
- `benchmarks/baseline/goose_server.goose`: Goose raw `tcp_*` transport server with the same fixed response and header-end scan.

Both intentionally omit Feather's HTTP parser, validation, router, middleware, request deadline, serializer error handling, and bounded drain. They measure the cost added on top of raw loopback accept/read/send and must not be treated as functionally equivalent servers.

### Experimental event loop

`experiments/event_loop/tests/event_loop_server.goose` runs the isolated Milestone 9-11 event-loop prototype with `--capacity 64`, 5000 ms request/response timeouts, and 5 ms poll interval. It runs the same `GET /plain` concurrency sweep (5 repetitions, 500 warm-up requests, 5,000 measured requests) and is reported separately from the production server.

The server's slot table supports at most 64 simultaneous Goose-owned connections. Client-side `max_active_connections` at c128/c256 counts the loadgen's in-flight TCP sockets, including connections queued in the OS backlog; it does not mean 128 or 256 active server slots. Higher concurrency exercises queueing and the experimental accept-and-close overflow policy; it is not production concurrency support.

### Memory suite

Three repetitions per scenario, 25 ms sampling, plus 250 ms idle snapshots for production, event-loop, native baseline, and Goose baseline processes.

Scenarios cover production plain at c16, 4096-byte echo at c32, maximum 8192-byte echo at c32, production JSON at c256, event loop at its 64-slot capacity, and both baselines at c16. Client and server process memory are stored separately in every run and summary; series samples are included.

Metric mapping:

| Field | Meaning |
| --- | --- |
| `working_set_bytes`, `max_working_set_bytes` | Sampled Working Set; `max_*` is the maximum sampled value across the run |
| `peak_working_set_bytes` | Windows `PROCESS_MEMORY_COUNTERS_EX.PeakWorkingSetSize` |
| `private_bytes`, `max_private_bytes` | Sampled `PrivateUsage`; `max_*` is maximum sampled |
| `peak_private_bytes` | Alias of `max_private_bytes`; Windows exposes no lifetime private-usage peak in this structure |
| `commit_bytes`, `max_commit_bytes` | Sampled `PagefileUsage` (commit) |
| `peak_commit_bytes` | Windows `PeakPagefileUsage` |

All byte values are raw bytes; tables in `docs/performance-analysis.md` divide by `1,048,576` and label the result MiB.

## Aggregation and spread

Each metric summary records `count`, `median`, `min`, `max`, all values, and `spread_percent_of_median = (max - min) / median * 100`. Medians, not best runs, are the primary summary. For even counts the median is the average of the two middle values. High spreads are retained and reported; host scheduling on this shared machine produced large outliers in some scenarios.

## Known artifact and method limits

- Official `server.json`, `baseline.json`, and `event-loop.json` were written before the runners were patched to include `client_process.peak_private_bytes` and `server_process.peak_private_bytes` in the summary metric list. Their per-run nested `client_process` and `server_process` objects already contain both fields, and `max_private_bytes` is the same value under the old summary key. The runner source now includes both keys for future runs. The official files were not rerun solely for this redundant alias.
- Only same-host Windows loopback was measured. No LAN, WAN, packet loss/reordering, TLS, keep-alive, or multi-host client/server topology was tested.
- One thread generates load in the loadgen; much of the server sweep is client-limited. Server-side capacity is not established by these numbers.
- The working tree was dirty during the run because Milestone 13-18 changes are uncommitted. The commit and dirty flag are recorded in `metadata.json`.
- Smoke result directories and compiled `.exe` files from harness development are cleanup artifacts, not measurements. Only `benchmarks/results/20261222-full/` is preserved as the official raw result set.

## Related documents

- `docs/stress-testing.md`: connection waves, protocol probes, volume stress, soak, skipped targets.
- `docs/performance-analysis.md`: measured results, baseline comparison, memory, bottleneck evidence, and limitations.
