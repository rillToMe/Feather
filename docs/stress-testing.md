# Feather Stress Testing

Milestone 18 stress and soak evidence. Stress runs search for failures, timeouts, recovery behavior, and memory growth under sustained or adversarial traffic. They are not best-case performance measurements.

Environment and artifact details match `docs/benchmarking.md`: Goose `v2026.6` (runtime `7dae532b125a`), clang `23.1.8` CLANG64, Windows 11 `10.0.26300`, i5-12450HX (8 cores/12 logical), 27.71 GiB RAM, same-host loopback only, official run `benchmarks/results/20261222-full/`.

All raw evidence is preserved in:

- `benchmarks/results/20261222-full/stress-scenarios.json`
- `benchmarks/results/20261222-full/stress-volume.json`
- `benchmarks/results/20261222-full/soak-5m.json`

## Commands

```powershell
pwsh -NoProfile -File benchmarks\scripts\run-stress-scenarios.ps1 -RunId 20261222-full
pwsh -NoProfile -File benchmarks\scripts\run-stress-volume.ps1 -RunId 20261222-full -Concurrency 8
pwsh -NoProfile -File benchmarks\scripts\run-soak.ps1 -RunId 20261222-full -Minutes 5 -SliceSeconds 10 -Concurrency 16
```

`run-stress-volume.ps1` defaults to targets `10000, 100000, 500000, 1000000` at concurrency 8, writes incrementally, and records skipped targets with reasons if a target cannot run. `run-soak.ps1` writes partial JSON with `status: "running"` after each slice and final `status: "passed"` only when completed with zero failures.

## Connection waves and protocol probes

### Connection waves

One production server process handled 20 waves of 500 requests at concurrency 32 after a 200-request warm-up. Every wave completed 500/500; all wave requests used one connection per request and verified `max_active_connections = 32`.

| Metric | Result |
| --- | --- |
| Waves | 20 |
| Measured requests | 10,000 |
| Failures | 0 |
| Wave throughput range | 7,026.3-9,642.1 rps |
| Median wave throughput | 8,637.7 rps |
| Wave elapsed range | 51.856-71.161 ms |
| Maximum wave p95 | 6.965 ms |
| Server alive after waves | Yes |
| Server working set | 4.85 MiB start -> 5.05 MiB end |
| Server private/commit | 3.81 MiB start -> 10.89 MiB end (first-load warm-up then stable) |

Raw per-wave values are in `stress-scenarios.json.waves.waves`.

### Protocol probes

Seven adversarial/error-path probes ran against one live production server process. Each probe is followed by a 100-request recovery check on the same process; all seven recovery checks succeeded 100/100 with zero failures, and the server stayed alive after every probe.

| Probe | Expected | Observed | Passed |
| --- | --- | --- | --- |
| Malformed header (`Bad Header: value`) | `400` | `400 Bad Request`, clean EOF, 67.894 ms | Yes |
| Malformed request line (`BADREQUEST`) | `400` | `400 Bad Request`, clean EOF, 1.189 ms | Yes |
| Oversized target (2049-byte target) | `414` | `414 URI Too Long`, clean EOF, 1.234 ms | Yes |
| Unsupported `Transfer-Encoding: chunked` | `501` | `501 Not Implemented`, clean EOF, 2.053 ms | Yes |
| Oversized body (8193 bytes via loadgen) | `413` | 10/10 requests `413`, 0 failures, 3.167 ms | Yes |
| Slow partial request (headers never completed) | Close around 5000 ms, no response | Closed after 5005.812 ms, empty response, EOF | Yes |
| Abrupt disconnect before request | Clean close and recovery | Closed immediately, recovery 100/100 | Yes |

These confirm the documented error mapping, absolute 5-second request deadline, zero-response timeout close, and recovery after malformed or disconnected clients. They do not test non-loopback network faults.

## Volume stress

Production server, `GET /plain`, concurrency 8, one request per connection, 100 warm-up requests before each target, full latency capture up to the 1,000,000-sample reservoir. Each target used a fresh server process. Runner timeout is 600,000 ms per target.

| Target | Result | Successful | Connection failures | Timeouts | Elapsed (s) | Throughput (rps) | p50 (ms) | p95 (ms) | p99 (ms) | Max (ms) | Client WS (MiB) | Client private (MiB) | Server WS (MiB) | Server peak commit (MiB) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 10,000 | passed | 10,000 | 0 | 0 | 1.112 | 8,995.1 | 0.552 | 1.459 | 1.895 | 4.384 | 5.19 | 1.20 | 5.05 | 10.89 |
| 100,000 | passed | 100,000 | 0 | 0 | 19.239 | 5,197.8 | 1.133 | 2.715 | 3.289 | 16.420 | 6.75 | 2.96 | 5.06 | 10.90 |
| 500,000 | passed | 500,000 | 0 | 0 | 96.059 | 5,205.1 | 1.097 | 2.639 | 3.314 | 15.081 | 12.67 | 9.36 | 5.05 | 10.89 |
| 1,000,000 | **failed** | 999,998 | 1 | 1 | 162.571 | 6,151.2 | 0.867 | 2.244 | 2.835 | 21,035.935 | 20.28 | 16.82 | 5.05 | 10.88 |

Skipped targets: none (`skipped` array is empty). All four targets ran to completion. Concurrency verification passed for all four (`max_active_connections = 8`). The 1,000,000 target exited loadgen with code `3` because 2 of 1,000,000 measured requests did not succeed: 1 connection failure and 1 timeout. Its measured success rate was 99.9998%. The attempt count excludes the 100-request warm-up (loadgen reported 1,000,000 attempted in the measured phase).

Observed details for the 1M target:

- Two failures out of 1,000,000 measured requests; no HTTP or protocol failures.
- One request reached the 5000 ms timeout or stalled long enough to produce a 21,035.935 ms maximum latency sample; the remaining percentiles stayed low (p99 2.835 ms), so this was an isolated tail event rather than general degradation.
- Throughput over the full 162.57 s remained similar to the 100k/500k targets (about 5.2k-6.2k rps).
- Server working set stayed flat at 5.05 MiB and peak commit at 10.88 MiB, effectively unchanged from 10k-500k targets. Client working set grew to 20.28 MiB and private bytes to 16.82 MiB; the loadgen retains all 999,998 latency samples (up to ~8 MiB for the `int64_t` sample array, plus connection state and process growth), so growth on the client side is expected from measurement storage and churn, while server memory stayed bounded.
- Client CPU was 84.91% of one core, server CPU 45.56%.

Root cause of the two 1M failures is not established. The harness recorded counts and timings but did not capture packet traces or Winsock error codes per failed connection. Candidate contributors include one-request-per-connection loopback churn at one million connects plus a host scheduling stall; this is a hypothesis, not a confirmed diagnosis. The failure is preserved as a real stress finding rather than hidden or tuned away.

## Five-minute soak

Configuration: `-Minutes 5 -SliceSeconds 10 -Concurrency 16`, production server kept alive across all slices, one 500-request initial warm-up, then 30 consecutive 10-second slices rotating six workloads (`plain`, `json`, `param`, `query`, `echo256`, `headers8`). Each slice starts a new loadgen process in duration mode; server process memory is sampled every 1000 ms and recorded as time series.

Result (`soak-5m.json.result`):

| Metric | Result |
| --- | --- |
| Status | `passed` |
| Target duration | 300 s |
| Measured elapsed | 298.719 s |
| Slices | 30 |
| Total attempted / completed / successful | 2,074,238 / 2,074,238 / 2,074,238 |
| Total failures | 0 |
| Overall throughput | 6,943.8 rps |
| Slice throughput range / median | 4,639.7-8,941.1 / 7,133.9 rps |
| Slice p95 range / worst p95 | 2.7-4.29 ms worst slice; max slice p95 4.29 ms |
| Worst slice p99 | 6.68 ms |
| Max latency in any slice | 3,015.003 ms (slice 11, `echo256`) |
| Client CPU range | 68.1-98.6% of one core |
| Server CPU range | 36.3-72.7% of one core |
| Server working set | 4.87 MiB start -> 5.40 MiB end, 5.40 MiB peak during slices |
| Server private/commit | 3.84 MiB before warm-up -> 10.88 MiB end, 10.93 MiB peak commit |
| Client peak working set across slices | 6.87 MiB |
| Client peak private across slices | 3.27 MiB |
| Server alive at end | Yes |

Per-workload soak totals (5 slices each):

| Workload | Slice throughput range (rps) | Median slice rps | Total completed |
| --- | --- | --- | --- |
| `plain` | 6,328.3-7,750.0 | 7,423.7 | 359,131 |
| `json` | 6,677.3-8,941.1 | 7,983.6 | 389,965 |
| `param` | 5,540.0-7,778.6 | 7,472.6 | 357,602 |
| `query` | 5,539.5-7,547.1 | 6,686.1 | 324,976 |
| `echo256` | 4,639.7-7,738.7 | 6,164.0 | 307,485 |
| `headers8` | 5,657.8-7,595.1 | 6,923.2 | 335,079 |

The server's private/commit memory rises from the idle startup snapshot to about 10.88-10.93 MiB during the initial warm-up and then stays flat across the remaining slices; working set moves only 4.87 -> 5.40 MiB. This is one five-minute run and does not prove absence of long-duration leaks. Slice 11 had a 3,015 ms max-latency outlier and lower throughput (4,639.7 rps) with zero failures, consistent with a host scheduling interruption rather than a request error.

### Skipped soak durations

The requirement listed soak targets of 5, 15, 30, and 60 minutes "where practical."

| Target | Status | Exact reason |
| --- | --- | --- |
| 5 minutes | Completed | Ran in official run; 30 slices, 2,074,238 requests, zero failures |
| 15 minutes | Not run | Skipped in this session due to interactive session time budget and shared-host benchmark duration; the suite already ran all microbenchmark, server, baseline, event-loop, memory, and volume-stress suites plus the 5-minute soak |
| 30 minutes | Not run | Skipped for the same session time budget; not practical to add 30+ minutes of continuous load in this session |
| 60 minutes | Not run | Skipped for the same session time budget; no isolated host was available for a one-hour continuous run |

The scripts support any of these durations without code changes:

```powershell
pwsh -NoProfile -File benchmarks\scripts\run-soak.ps1 -RunId <run-id> -Minutes 15 -SliceSeconds 10 -Concurrency 16
pwsh -NoProfile -File benchmarks\scripts\run-soak.ps1 -RunId <run-id> -Minutes 30 -SliceSeconds 10 -Concurrency 16
pwsh -NoProfile -File benchmarks\scripts\run-soak.ps1 -RunId <run-id> -Minutes 60 -SliceSeconds 10 -Concurrency 16
```

No claim is made about 15/30/60-minute stability, leak behavior, or long-duration failure rates.

## Interpretation and remaining risks

- The 1M request target failed acceptance because 2 requests failed; this is a stress finding, not a benchmark regression hidden by retries. The 10k/100k/500k targets passed with zero failures.
- The suite verifies recovery after malformed/oversized requests, slow partial requests, and abrupt disconnects on loopback. It does not cover non-loopback loss/reordering, half-open internet clients, or malicious load.
- Server memory remained flat across volume and soak runs; client memory grows with retained latency samples and connection churn. OS kernel socket-buffer memory is not included in process counters.
- No production code was changed in response to stress results. Follow-up investigation for the 1M tail failure would need per-connection error capture or packet/trace instrumentation, which is outside Milestone 18's benchmark-only scope.
