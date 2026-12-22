# Feather Performance Analysis

Milestone 18 measurement analysis for official run `benchmarks/results/20261222-full/`. No production code, architecture, limits, or public APIs were changed to improve these numbers. Numbers are same-host Windows loopback snapshots, not production SLAs or capacity claims.

Environment: Goose `v2026.6` (runtime `7dae532b125a`), clang `23.1.8` (MSYS2 CLANG64), Windows 11 Home `10.0.26300` 64-bit, Intel Core i5-12450HX (8 cores/12 logical), 27.71 GiB RAM, PowerShell `7.6.6`. Full methodology and artifact schema are in `docs/benchmarking.md`; stress results are in `docs/stress-testing.md`.

## Executive summary

- All production server benchmark reps completed with zero failures: 80/80 production reps, 90/90 baseline reps, 45/45 event-loop reps, 21/21 memory reps; concurrency was verified for every rep.
- Production server medians plateau at roughly 8.4k-11.0k requests/s for concurrency 2-256 and several c16 workloads, with p50 latency rising from 0.106 ms at c1 to 20.289 ms at c256. A single loadgen process is the apparent limiter: client CPU is 92.7-98.0% of one core for production c2-c256 while server CPU is 42.5-66.8%, and server CPU never reached the 80% heuristic threshold in any suite.
- The fixed-response native C and raw Goose baselines also plateau around 8.1k-9.7k rps, supporting the client/loopback bottleneck interpretation. The server's own throughput ceiling is not established.
- Microbenchmark medians range from 28.1k ops/s (`parser/max_headers`) to 313.7M ops/s (`serializer/response_invalid_header` fast failure path). Normal parser cases are 1.84M-4.71M ops/s; normal serializer cases are 4.13M-84.0M ops/s; router cases are 61.9k-662.0k ops/s; facade cases are 395.8k-64.0M ops/s.
- Server memory stays flat at about 5.05 MiB working set and 10.89 MiB commit during measured load (idle 4.85/3.80 MiB). Client memory grows with concurrency and retained latency samples, reaching 6.05 MiB working set at c256 in the memory suite and 20.28 MiB in the 1M stress run.
- Stress: 10k/100k/500k volume targets and the 5-minute soak passed with zero failures; the 1,000,000 target recorded 2 failures (1 connection failure, 1 timeout), 999,998 successful requests, and a 21,035.9 ms maximum latency. 15/30/60-minute soaks were skipped for session time budget. See `docs/stress-testing.md`.

## Microbenchmarks

Method: five repetitions per case, 10,000 warm-up operations before timing, 2,000 QPC latency samples per rep. Parser runs 100,000 operations per rep; serializer/router/facade run 50,000. Tables show median ops/s, spread as `(max-min)/median*100`, and median latency in nanoseconds. Every parser/serializer/facade case validated its expected outcome; router cases counted expected handled/other outcomes. Latency samples include QPC overhead (about 100 ns granularity), so ops/s is the primary metric.

### Parser (16 cases, 100k ops/rep)

| Case | Median ops/s | Spread % | Avg ns | p50 ns | p95 ns | p99 ns |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `parser/minimal_get` | 4,713,601.6 | 7.8 | 233 | 200 | 300 | 300 |
| `parser/multiple_headers` | 1,843,368.9 | 8.0 | 570 | 500 | 600 | 900 |
| `parser/query_params` | 3,417,319.7 | 4.3 | 323 | 300 | 400 | 500 |
| `parser/path_params` | 4,140,478.1 | 15.0 | 277 | 300 | 400 | 500 |
| `parser/post_small_body` | 2,629,758.9 | 37.7 | 360 | 300 | 400 | 600 |
| `parser/post_medium_body` | 2,471,265.4 | 14.3 | 431 | 400 | 700 | 700 |
| `parser/post_near_max_body` | 2,248,813.2 | 9.1 | 461 | 400 | 500 | 800 |
| `parser/binary_body` | 2,796,006.2 | 5.2 | 390 | 400 | 400 | 600 |
| `parser/headers_and_query` | 2,195,929.6 | 5.0 | 496 | 500 | 500 | 800 |
| `parser/invalid_request` | 9,048,791.1 | 11.3 | 132 | 100 | 200 | 200 |
| `parser/incomplete_request` | 10,502,767.5 | 19.1 | 122 | 100 | 200 | 200 |
| `parser/conflicting_content_length` | 4,490,607.9 | 3.9 | 241 | 200 | 300 | 300 |
| `parser/unsupported_transfer_encoding` | 5,141,784.7 | 12.7 | 215 | 200 | 200 | 300 |
| `parser/max_target_body` | 435,147.9 | 15.0 | 2,270 | 2,200 | 2,300 | 3,300 |
| `parser/max_headers` | 28,079.5 | 22.5 | 31,099 | 29,600 | 41,300 | 67,200 |
| `parser/oversized_target` | 828,790.2 | 2.4 | 1,187 | 1,200 | 1,200 | 1,500 |

Parser observations: valid request cases are 1.84M-4.71M ops/s; early rejection/incomplete detection is faster (4.49M-10.50M ops/s). The clear micro-level outlier is `parser/max_headers` at 28.1k ops/s (16,000-byte header value), followed by `max_target_body` at 435.1k ops/s. Parse request validation is a negligible fraction of the loopback server timing unless headers/target are near maximum size.

### Serializer (16 cases, 50k ops/rep)

| Case | Median ops/s | Spread % | Avg ns | p50 ns | p95 ns | p99 ns |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `serializer/response_minimal` | 38,494,110.4 | 22.7 | 39 | 0 | 100 | 100 |
| `serializer/response_multiple_headers` | 4,133,973.8 | 8.0 | 293 | 300 | 400 | 400 |
| `serializer/response_small_text` | 15,048,003.1 | 31.0 | 74 | 100 | 100 | 100 |
| `serializer/response_medium` | 12,343,240.8 | 19.5 | 90 | 100 | 100 | 100 |
| `serializer/response_large` | 10,373,659.2 | 7.7 | 116 | 100 | 200 | 200 |
| `serializer/response_near_max` | 7,580,236.8 | 15.3 | 158 | 200 | 200 | 300 |
| `serializer/response_binary` | 12,284,710.4 | 11.2 | 92 | 100 | 100 | 200 |
| `serializer/response_head` | 17,026,493.2 | 8.8 | 66 | 100 | 100 | 100 |
| `serializer/response_bodyless_204` | 84,005,376.3 | 39.2 | 31 | 0 | 100 | 100 |
| `serializer/response_capacity_failure` | 43,047,783.0 | 32.3 | 39 | 0 | 100 | 100 |
| `serializer/response_invalid_header` | 313,676,286.1 | 49.8 | 26 | 0 | 100 | 100 |
| `serializer/response_status_201` | 39,329,819.9 | 21.5 | 35 | 0 | 100 | 100 |
| `serializer/response_status_404` | 39,625,931.2 | 19.5 | 42 | 0 | 100 | 100 |
| `serializer/request_minimal` | 24,174,442.8 | 39.4 | 56 | 100 | 100 | 100 |
| `serializer/request_multiple_headers` | 6,118,677.9 | 5.7 | 174 | 200 | 200 | 300 |
| `serializer/request_post_medium` | 6,831,627.7 | 16.8 | 159 | 200 | 200 | 300 |

Serializer observations: normal response cases are 4.13M-84.0M ops/s, with the multi-header case the slowest successful path at 4.13M ops/s and 293 ns average. Bodyless/status responses and validation-failure paths are much faster because they write little or no output. High spreads (up to 49.8%) are attributed to host scheduling and small absolute timings around QPC resolution; medians are reported, not best reps.

### Router (11 cases, 50k ops/rep)

| Case | Median ops/s | Spread % | Avg ns | p50 ns | p95 ns | p99 ns |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `router/root_static` | 270,908.0 | 18.0 | 3,774 | 3,400 | 5,100 | 11,800 |
| `router/static_route_table` | 86,310.4 | 2.5 | 11,521 | 10,400 | 13,800 | 22,400 |
| `router/param_route` | 185,323.8 | 3.2 | 5,242 | 5,000 | 6,600 | 7,400 |
| `router/multi_param_route` | 82,569.1 | 9.4 | 12,230 | 10,900 | 14,800 | 37,500 |
| `router/query_parse` | 105,846.0 | 59.1 | 9,376 | 8,600 | 10,900 | 26,600 |
| `router/param_and_query` | 61,892.1 | 12.1 | 17,245 | 14,900 | 22,600 | 57,200 |
| `router/not_found` | 107,971.1 | 9.6 | 8,803 | 8,500 | 9,800 | 13,700 |
| `router/method_not_allowed` | 96,545.3 | 18.5 | 10,297 | 9,600 | 12,600 | 18,800 |
| `router/automatic_options` | 88,500.9 | 12.5 | 11,352 | 10,700 | 13,200 | 23,900 |
| `router/middleware_one` | 662,022.8 | 2.5 | 1,561 | 1,500 | 1,600 | 2,100 |
| `router/middleware_three` | 631,355.4 | 3.3 | 1,582 | 1,500 | 1,600 | 2,100 |

Router observations: middleware-only dispatch is 631k-662k ops/s, while route-table/query combinations are 61.9k-108.0k ops/s; `param_and_query` is the slowest at 61.9k ops/s and 17.2 microseconds average. `query_parse` has the highest spread (59.1%) despite low absolute time. At a loopback server rate near 9k req/s, even the slowest router case has roughly 6-7x headroom on one core, though this microbenchmark does not include full request parse/serialize/socket work.

### Facade (6 cases, 50k ops/rep)

| Case | Median ops/s | Spread % | Avg ns | p50 ns | p95 ns | p99 ns |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `facade/request_accessors` | 63,979,526.6 | 17.3 | 33 | 0 | 100 | 100 |
| `facade/request_query` | 395,770.6 | 13.1 | 2,450 | 2,400 | 2,600 | 3,300 |
| `facade/response_text` | 17,400,988.4 | 13.3 | 84 | 100 | 100 | 100 |
| `facade/response_json_small` | 7,094,110.5 | 7.6 | 173 | 200 | 200 | 200 |
| `facade/response_json_invalid` | 13,181,482.7 | 10.6 | 103 | 100 | 100 | 200 |
| `facade/response_build_commit` | 9,847,947.7 | 2.5 | 141 | 100 | 200 | 200 |

Facade observations: accessors and response construction helpers are 7.1M-64.0M ops/s. Query access is 395.8k ops/s (2.45 microseconds average), consistent with query scanning/decoding being the dominant facade helper cost; it remains a small fraction of a 0.1-0.3 ms server request path.

### Microbenchmark process memory

Process peaks are recorded per case and repetition in each suite JSON. Across cases, median peak working set is 4.61-5.29 MiB; max private bytes is 0.39-12.73 MiB; peak commit is 4.75-12.84 MiB. Short-lived processes show different allocator/runtime reservation states by case (for example parser invalid paths around 5.6 MiB private vs valid-input cases around 6.66 MiB; router cases around 11.7-12.7 MiB; serializer cases either ~0.4 or ~10.7 MiB). These are per-case process lifetime peaks, not evidence of per-operation allocation or leaks.

## Server benchmarks

### Production server: concurrency sweep, `GET /plain`

Five repetitions per scenario, 500 warm-up + 5,000 measured requests per rep, one request per connection, fresh server process per rep. Values are medians over 5 reps; spread is `(max-min)/median*100`. All scenarios had 0 failures out of 25,000 measured requests + warm-ups, concurrency verified 5/5.

| Concurrency | Median rps | Spread % | p50 ms | p95 ms | p99 ms | Client CPU % (1 core) | Server CPU % (1 core) | Client-bottleneck runs | Server-bottleneck runs |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 6,392.3 | 39.7 | 0.106 | 0.251 | 0.336 | 75.38 | 31.73 | 1/5 | 0/5 |
| 2 | 10,405.5 | 12.7 | 0.156 | 0.256 | 0.369 | 97.45 | 48.46 | 5/5 | 0/5 |
| 4 | 10,955.2 | 8.2 | 0.209 | 0.540 | 0.763 | 96.39 | 42.46 | 5/5 | 0/5 |
| 8 | 10,510.8 | 24.9 | 0.471 | 1.187 | 1.631 | 92.68 | 46.09 | 5/5 | 0/5 |
| 16 | 8,686.6 | 76.6 | 1.206 | 2.836 | 3.550 | 96.23 | 66.84 | 4/5 | 0/5 |
| 32 | 9,560.3 | 11.0 | 2.379 | 4.491 | 5.790 | 97.95 | 58.37 | 5/5 | 0/5 |
| 64 | 9,319.4 | 5.8 | 4.983 | 6.245 | 11.063 | 94.58 | 56.97 | 5/5 | 0/5 |
| 128 | 9,429.0 | 15.6 | 10.049 | 11.537 | 12.345 | 93.26 | 51.42 | 5/5 | 0/5 |
| 256 | 9,183.5 | 11.0 | 20.289 | 26.702 | 26.702 | 95.93 | 55.12 | 5/5 | 0/5 |

Key observations:

- Throughput jumps from 6,392 rps at c1 to 10,406-10,955 rps at c2-c4, then remains around 8.7k-10.5k rps through c256. The c16 median is depressed by one scheduling outlier rep (2,936 rps; other four reps 8,292-9,592 rps), producing a 76.6% spread.
- At c2 and above, client CPU is 92.7-98.0% of one core; server CPU is 42.5-66.8%. The production server never reached the 80% server heuristic threshold. The client process is the limiting resource in this test setup; these results cannot measure the server's maximum throughput.
- Latency increases with concurrency as expected for one-request-per-connection queueing: p50 0.106 ms (c1) -> 1.206 ms (c16) -> 20.289 ms (c256), p95 0.251 -> 2.836 -> 26.702 ms. Throughput stays roughly flat, so added concurrency mostly adds queue/connection waiting time rather than throughput.
- All 80 production reps: 0 failures, 80/80 concurrency-verified, 80/80 warm-up OK, 71/80 reps flagged client CPU >= 80%, 0/80 flagged server CPU >= 80%.

### Production server: c16 workload scenarios

All runs had 0 failures out of 25,000 measured requests each.

| Scenario | Median rps | Spread % | p50 ms | p95 ms | p99 ms | Client CPU % | Server CPU % | Client-bottleneck runs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `GET /json` | 6,537.9 | 83.7 | 1.225 | 6.883 | 10.267 | 77.71 | 45.91 | 2/5 |
| `GET /json` + 8 headers | 9,262.0 | 3.3 | 1.129 | 2.648 | 3.247 | 93.98 | 57.01 | 5/5 |
| `GET /users/123` | 8,390.8 | 68.2 | 1.312 | 2.983 | 3.677 | 93.63 | 44.96 | 5/5 |
| `GET /search?q=feather&limit=10&sort=name` | 9,402.8 | 56.2 | 1.127 | 2.595 | 3.226 | 92.42 | 57.61 | 4/5 |
| `POST /echo` 64-byte body | 9,236.4 | 9.0 | 1.121 | 2.625 | 3.382 | 96.01 | 54.75 | 5/5 |
| `POST /echo` 1024-byte body | 9,647.7 | 13.8 | 1.115 | 2.535 | 3.102 | 97.22 | 47.20 | 5/5 |
| `POST /echo` 4096-byte body | 8,386.3 | 17.2 | 1.229 | 2.903 | 3.711 | 96.02 | 53.57 | 5/5 |

Workload observations: median throughput is 6.5k-9.6k rps with all failures at zero. The `/json` and `/users/123` scenarios have high spreads (83.7% and 68.2%) from low-throughput repetitions (4,182-4,318 rps) mixed with ~9.6k rps runs; medians and spreads are reported rather than discarding outliers. Increasing request body size from 64 to 4096 bytes has limited visible effect at c16 under client CPU saturation (p95 2.625 -> 2.903 ms, throughput within noise). Server process peak commit stays 10.89-10.90 MiB across all workloads.

### Baseline and event-loop comparison

Values are median rps / median p95 ms. All baseline and event-loop reps also had zero failures and verified concurrency. Native C and raw Goose baselines intentionally skip HTTP parsing/routing/lifecycle policy; event loop is the isolated experimental prototype (capacity 64).

| Concurrency | Production rps / p95 | Native C baseline rps / p95 | Goose raw baseline rps / p95 | Event loop rps / p95 |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 6,392.3 / 0.251 | 5,793.8 / 0.268 | 4,600.8 / 0.342 | 7,104.3 / 0.192 |
| 2 | 10,405.5 / 0.256 | 8,885.0 / 0.343 | 8,887.3 / 0.344 | 10,265.0 / 0.246 |
| 4 | 10,955.2 / 0.540 | 9,237.3 / 0.719 | 9,267.4 / 0.726 | 10,454.4 / 0.573 |
| 8 | 10,510.8 / 1.187 | 9,413.7 / 1.343 | 9,554.9 / 1.330 | 10,753.3 / 1.139 |
| 16 | 8,686.6 / 2.836 | 9,608.0 / 2.339 | 9,674.8 / 2.405 | 10,874.6 / 2.204 |
| 32 | 9,560.3 / 4.491 | 9,317.3 / 3.417 | 9,599.8 / 3.254 | 10,749.0 / 3.136 |
| 64 | 9,319.4 / 6.245 | 9,293.0 / 6.053 | 9,242.7 / 6.289 | 8,782.5 / 7.661 |
| 128 | 9,429.0 / 11.537 | 8,994.8 / 13.042 | 9,321.0 / 11.963 | 9,062.4 / 12.421 |
| 256 | 9,183.5 / 26.702 | 8,054.3 / 29.630 | 8,602.9 / 29.343 | 8,839.2 / 26.400 |

Interpretation:

- All four server implementations land in roughly the same 8k-11k rps band at concurrency 2-256. Production Feather is not meaningfully slower or faster than the fixed-response baselines in this harness: the single loadgen process and loopback connection churn dominate. A fixed-response native baseline being lower at c1 (5,794 vs 6,392) and c256 (8,054 vs 9,183) further shows measurement noise/client effects exceed framework cost differences at this scale. Do not attribute the similarity to zero Feather overhead; it means this harness cannot isolate it at server level.
- Baseline spreads are also large at the top end: native c256 spread 63.8%, Goose raw c256 spread 64.4%, Goose raw c1 63.2%. Native and raw Goose client CPU medians are 76.9-97.9% and 79.1-97.9% respectively; all 90 baseline reps had zero server-bottleneck flags and 78/90 had client-bottleneck flags.
- Production p95 is comparable to both baselines at every concurrency (for example c16: 2.84 vs 2.34/2.41 ms; c64: 6.25 vs 6.05/6.29 ms; c128: 11.54 vs 13.04/11.96 ms). This does not establish Feather's overhead as zero; it establishes that overhead is below the resolution/noise floor of this client-limited single-host test.

### Experimental event loop (reported separately)

| Concurrency | Median rps | Spread % | p50 ms | p95 ms | p99 ms | Client CPU % | Server CPU % | Server WS / private (MiB) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 7,104.3 | 22.9 | 0.101 | 0.192 | 0.340 | 74.59 | 34.13 | 9.06 / 10.81 |
| 2 | 10,265.0 | 20.5 | 0.155 | 0.246 | 0.517 | 96.34 | 47.87 | 9.07 / 10.81 |
| 4 | 10,454.4 | 8.4 | 0.214 | 0.573 | 0.940 | 88.17 | 45.02 | 9.06 / 10.81 |
| 8 | 10,753.3 | 3.3 | 0.461 | 1.139 | 1.579 | 96.79 | 43.76 | 9.06 / 10.81 |
| 16 | 10,874.6 | 5.9 | 0.976 | 2.204 | 2.733 | 93.78 | 35.77 | 9.06 / 10.80 |
| 32 | 10,749.0 | 10.6 | 2.060 | 3.136 | 5.045 | 95.97 | 49.93 | 9.07 / 10.82 |
| 64 | 8,782.5 | 63.2 | 5.313 | 7.661 | 13.370 | 94.67 | 51.31 | 9.07 / 10.82 |
| 128 | 9,062.4 | 6.1 | 10.304 | 12.421 | 12.820 | 98.70 | 54.77 | 9.06 / 10.81 |
| 256 | 8,839.2 | 55.4 | 21.176 | 26.400 | 26.400 | 91.96 | 49.43 | 9.07 / 10.82 |

Event-loop observations:

- Throughput peaks at 10.3k-10.9k rps for c2-c32; c64 drops to 8,782 rps with a 63.2% spread, and c128/c256 remain near 8.8k-9.1k. Latency grows with concurrency (p50 0.101 ms at c1 to 21.176 ms at c256).
- The prototype has 64 Goose-owned connection slots. At c128/c256, the loadgen's client-side in-flight count exceeds 64 because additional TCP connections wait in the OS backlog while the server services at most 64 slots. Zero failures in these runs mean the backlog absorbed excess connections at this traffic rate, not that the server handled more than 64 slots concurrently. Overflow is tested separately in the event-loop suite (accept-and-close rejections counted by the server).
- Event loop steady-state server working set is 9.06-9.07 MiB and private/commit 10.80-10.82 MiB, about 4 MiB more working set than the sequential server due to the fixed slot table's inline buffers. Client CPU 74.6-98.7%; server CPU 34.1-54.8%; 40/45 reps flagged client bottleneck, 0/45 server bottleneck.
- The event loop is an isolated experiment: synchronous handlers still block all slots, there is no signal-driven shutdown, and connection-full policy is immediate close. These numbers do not make it a production concurrency recommendation.

## Process memory

### Idle snapshots

Taken 250 ms after readiness, before load. MiB values = bytes / 1,048,576.

| Process | Working set | Peak working set | Private | Commit | Peak commit |
| --- | ---: | ---: | ---: | ---: | ---: |
| Production server | 4.85 | 4.85 | 3.80 | 3.80 | 3.84 |
| Event loop | 9.02 | 9.02 | 10.81 | 10.81 | 10.81 |
| Native baseline | 4.71 | 4.71 | 0.67 | 0.67 | 0.67 |
| Goose raw baseline | 4.76 | 4.76 | 2.73 | 2.73 | 2.73 |

### Memory suite scenarios (3 repetitions, medians)

| Scenario | Median rps | Failures | Client WS | Client private | Client peak commit | Server WS | Server private | Server peak commit | Client CPU % | Server CPU % |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Production plain c16 (5000) | 9,073.7 | 0 | 5.34 | 1.33 | 1.33 | 5.06 | 10.89 | 10.89 | 89.73 | 57.54 |
| Production echo 4096 c32 (1000) | 8,764.3 | 0 | 5.05 | 1.78 | 1.80 | 5.05 | 10.89 | 10.89 | 63.67 | 42.68 |
| Production echo 8192 c32 (1000) | 8,951.4 | 0 | 5.18 | 1.78 | 1.79 | 5.06 | 10.92 | 10.92 | 78.59 | 31.80 |
| Production `/json` c256 (2000) | 8,842.4 | 0 | 6.05 | 9.04 | 9.04 | 5.05 | 10.89 | 10.89 | 91.16 | 47.32 |
| Event loop plain c64 (5000) | 9,056.5 | 0 | 5.16 | 2.89 | 2.92 | 9.06 | 10.81 | 10.86 | 95.59 | 52.10 |
| Native baseline c16 (5000) | 9,381.6 | 0 | 5.34 | 1.33 | 1.33 | 4.76 | 0.68 | 0.68 | 90.61 | 45.19 |
| Goose raw baseline c16 (5000) | 9,677.0 | 0 | 5.34 | 1.34 | 1.34 | 4.80 | 2.74 | 2.74 | 93.01 | 36.49 |

All values are MiB, medians over 3 reps. Client/server columns are independent process measurements. The production server stays at 5.05-5.06 MiB working set and 10.89-10.92 MiB private/commit across c16-c256 and body sizes up to the 8192-byte maximum; most of its private/commit footprint is fixed runtime/first-load state, not per-connection growth. The event-loop server stays at 9.06 MiB working set due to its fixed 64-slot inline buffers. Client working set grows from 5.34 MiB at c16 to 6.05 MiB at c256, and client private from 1.33 to 9.04 MiB, reflecting loadgen per-connection latency-sampling/allocation state at 256 concurrent connections. The 5-minute soak's server working set grew only 4.87 -> 5.40 MiB and private stayed ~10.88-10.93 MiB after warm-up; those are bounded-run observations, not proof against long-term leaks.

## Bottleneck evidence

| Area | Evidence | Interpretation / confidence |
| --- | --- | --- |
| Load generator / client process | Client CPU >= 80% of one core in 71/80 production runs, 78/90 baseline runs, 40/45 event-loop runs, 15/21 memory runs (204/236 total server-style runs). Production c2-c256 client medians 92.68-97.95% vs server 42.46-66.84%. | Strong evidence that a single loadgen process limits the server sweeps. Server CPU never >= 80% (0/236). The exact split between client CPU, Winsock loopback, and connection churn is not separable without a multi-client/remote setup. High confidence for "not server CPU-bound"; low confidence for any specific server ceiling. |
| Server throughput ceiling | Native fixed-response C (8.05k-9.61k rps), raw Goose (8.60k-9.67k), production (8.39k-10.96k), and event loop (8.78k-10.87k) all plateau in the same ~9-11k band at c2+. | Cannot establish Feather's server ceiling or framework overhead from these runs. The fixed-response baselines performing no better than the full server in this harness (and sometimes lower at c1/c256) shows shared client/loopback/time-churn cost dominates. |
| Queueing / connection model | Production p50 0.106 -> 20.289 ms and p95 0.251 -> 26.702 ms from c1 to c256 while rps stays ~9k; one request per connection; sequential server. Event loop shows similar p50 0.101 -> 21.176 ms. | Strong evidence of queueing/connection-wait latency growth with client concurrency; the test cannot separate OS backlog time, connect/close cost, and Feather accept/handle time. Higher client concurrency is not parallel execution. |
| Micro-level protocol costs | Parser 1.84M-4.71M ops/s normal, 28.1k for 16 KB header; router 61.9k (`param_and_query`) to 662k (`middleware_one`) ops/s; facade query 395.8k ops/s vs accessors 64M; serializer normal 4.13M-84M ops/s. | Useful for locating CPU-heavy paths (large header parsing, query/route combinations, multi-header serialization), but microbench ops/s are not additive server predictions. At ~9k rps, these per-operation costs are small compared with client/loopback limitation; no production optimization was made. |
| Memory growth | Production server flat ~5.05 MiB WS / 10.89 MiB commit across c16-c256, 10k-1M stress, and 5-min soak after warm-up. Client grows to 6.05 MiB WS at c256 and 20.28 MiB in 1M stress (retained up to 1M latency samples). | Strong bounded-run evidence that server process memory does not grow with connection volume; client growth is expected measurement/client-state overhead. Does not cover kernel socket memory or multi-hour runs. |
| 1M stress tail | 1/1,000,000 connection failure, 1 timeout, 21,035.9 ms max latency; p99 2.835 ms; server memory flat; loadgen exit 3. | Real stress failure, not benchmark regression. No packet/error-code capture, so root cause is unconfirmed; one-connection-per-request loopback churn or host scheduling interruption are hypotheses. |
| Latency variance / outliers | Medians hide large host-scheduling outliers: production c16 spread 76.6% (rep1 2,936 rps vs rep5 9,592), `/json` c16 spread 83.7%, event-loop c64 spread 63.2%, c256 baseline spreads ~64%, soak slice 11 max 3,015 ms / 4,640 rps with 0 failures. | Spreads are retained and reported as required; single-number claims based on best runs would be misleading. Shared-host scheduling noise limits precision; medians are the primary summary. |
| Event-loop capacity | 64 server slots; c128/c256 loadgen sockets queued in OS backlog; zero failures at c2-c256; c64 spread 63.2%. | Not evidence for production concurrency beyond 64 or for non-blocking handler execution. Experimental prototype remains separate from the production server. |

## Limitations and next measurements

- Single host, single loadgen process, Windows loopback, one request per connection. No remote host, multiple load generators, non-loopback network, keep-alive, TLS, or IPv6/DNS.
- Server ceiling not measured due to client bottleneck. A follow-up should use multiple loadgen processes or a second host, CPU-affinity isolation, and per-core/server-side queue metrics.
- The 1M stress failures need per-connection Winsock error capture / packet traces before assigning a cause. Do not tune production code from this result.
- 15/30/60-minute soak targets were skipped for session time budget; only the 5-minute soak was measured. Longer runs on an isolated host are required for stability/leak conclusions.
- Microbenchmark latencies include QPC overhead and high spreads; throughput medians over 5 repetitions are more reliable than single-shot timing claims. No statistical confidence intervals were computed.
- No production source changes were made in Milestone 18; these findings are evidence for future, separately approved work.

## Related documents

- `docs/benchmarking.md`
- `docs/stress-testing.md`
- `benchmarks/results/20261222-full/metadata.json`
