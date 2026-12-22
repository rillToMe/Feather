param(
    [string]$RunId = '',
    [string]$ResultsDir = '',
    [int]$Repetitions = 0
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\common\BenchServerRunner.ps1')

$context = Get-BenchRunContext -RunId $RunId -ResultsDir $ResultsDir
if ($Repetitions -le 0) {
    $Repetitions = 5
}
$ports = $script:BenchConfig.ports
$concurrencies = @(1, 2, 4, 8, 16, 32, 64, 128, 256)
$requests = 5000
$warmupRequests = [int]$script:BenchConfig.warmup.server_warmup_requests
$sampleIntervalMs = [int]$script:BenchConfig.server_sampling_interval_ms
$summaryMetrics = @(
    'completed_rps',
    'throughput_rps',
    'latency_avg_ms',
    'p50_ms',
    'p90_ms',
    'p95_ms',
    'p99_ms',
    'max_ms',
    'failure_count',
    'success_rate_percent',
    'max_active_connections',
    'client_process.cpu_percent_one_core',
    'client_process.cpu_time_ms',
    'client_process.max_working_set_bytes',
    'client_process.max_private_bytes',
    'client_process.peak_private_bytes',
    'client_process.max_commit_bytes',
    'client_process.peak_commit_bytes',
    'server_process.cpu_percent_one_core',
    'server_process.cpu_time_ms',
    'server_process.max_working_set_bytes',
    'server_process.peak_working_set_bytes',
    'server_process.max_private_bytes',
    'server_process.peak_private_bytes',
    'server_process.max_commit_bytes',
    'server_process.peak_commit_bytes'
)

$productionExe = Join-Path $script:BenchRepoRoot 'benchmarks\server\bench_server.exe'
$nativeExe = Join-Path $script:BenchRepoRoot 'benchmarks\baseline\native_server.exe'
$gooseBaselineExe = Join-Path $script:BenchRepoRoot 'benchmarks\baseline\goose_server.exe'
foreach ($required in @($productionExe, $nativeExe, $gooseBaselineExe)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "Missing benchmark executable: $required. Run benchmarks/scripts/build-all.ps1 first."
    }
}

function New-LoadgenArgs {
    param(
        [int]$Port,
        [string]$Path = '/plain',
        [int]$Connections = 1,
        [int]$RequestCount = 1000,
        [string]$Method = 'GET',
        [int]$BodyBytes = 0,
        [int]$HeaderCount = 0
    )
    $arguments = @(
        '--port', [string]$Port,
        '--path', $Path,
        '--connections', [string]$Connections,
        '--requests', [string]$RequestCount,
        '--warmup-requests', [string]$warmupRequests,
        '--timeout-ms', '5000',
        '--method', $Method
    )
    if ($BodyBytes -gt 0) {
        $arguments += @('--body-bytes', [string]$BodyBytes)
    }
    if ($HeaderCount -gt 0) {
        $arguments += @('--header-count', [string]$HeaderCount)
    }
    return $arguments
}

$productionScenarios = @()
foreach ($connections in $concurrencies) {
    $args = New-LoadgenArgs -Port ([int]$ports.production_server) -Path '/plain' -Connections $connections -RequestCount $requests
    $scenario = Measure-BenchScenario `
        -Name "production-plain-c$connections" `
        -Executable $productionExe `
        -ServerArguments @([string]$ports.production_server) `
        -ReadyPattern 'BENCH_SERVER_READY' `
        -LoadGenArguments $args `
        -Repetitions $Repetitions `
        -SampleIntervalMs $sampleIntervalMs `
        -SummaryMetrics $summaryMetrics
    $scenario['extra'] = [ordered]@{ workload = 'GET /plain'; server = 'production-router-facade'; concurrency = $connections }
    $productionScenarios += $scenario
    Write-Host "Checked production plain c=$connections"
}

$productionWorkloads = @(
    @{ name = 'production-json-c16'; path = '/json'; method = 'GET'; body = 0; headers = 0; description = 'GET /json' },
    @{ name = 'production-headers8-c16'; path = '/json'; method = 'GET'; body = 0; headers = 8; description = 'GET /json with 8 extra headers' },
    @{ name = 'production-param-c16'; path = '/users/123'; method = 'GET'; body = 0; headers = 0; description = 'GET /users/123' },
    @{ name = 'production-query-c16'; path = '/search?q=feather&limit=10&sort=name'; method = 'GET'; body = 0; headers = 0; description = 'GET /search with query' },
    @{ name = 'production-echo64-c16'; path = '/echo'; method = 'POST'; body = 64; headers = 0; description = 'POST /echo 64-byte body' },
    @{ name = 'production-echo1024-c16'; path = '/echo'; method = 'POST'; body = 1024; headers = 0; description = 'POST /echo 1024-byte body' },
    @{ name = 'production-echo4096-c16'; path = '/echo'; method = 'POST'; body = 4096; headers = 0; description = 'POST /echo 4096-byte body' }
)
foreach ($workload in $productionWorkloads) {
    $args = New-LoadgenArgs `
        -Port ([int]$ports.production_server) `
        -Path $workload.path `
        -Connections 16 `
        -RequestCount $requests `
        -Method $workload.method `
        -BodyBytes $workload.body `
        -HeaderCount $workload.headers
    $scenario = Measure-BenchScenario `
        -Name $workload.name `
        -Executable $productionExe `
        -ServerArguments @([string]$ports.production_server) `
        -ReadyPattern 'BENCH_SERVER_READY' `
        -LoadGenArguments $args `
        -Repetitions $Repetitions `
        -SampleIntervalMs $sampleIntervalMs `
        -SummaryMetrics $summaryMetrics
    $scenario['extra'] = [ordered]@{ workload = $workload.description; server = 'production-router-facade'; concurrency = 16 }
    $productionScenarios += $scenario
    Write-Host "Checked $($workload.name)"
}

$productionDocument = [ordered]@{
    schema_version = 1
    run_id = $context.RunId
    suite = 'server-production'
    timestamp_utc = [DateTime]::UtcNow.ToString('o')
    metadata = $context.Metadata
    parameters = [ordered]@{
        repetitions = $Repetitions
        requests_per_run = $requests
        warmup_requests = $warmupRequests
        concurrency_values = $concurrencies
        sample_interval_ms = $sampleIntervalMs
        connection_model = 'one HTTP request per TCP connection; loadgen pre-warms each repetition before measurement'
        client_bottleneck_threshold = 'one-core CPU >= 80% at sampling points (heuristic; confirm with counters and CPU time)'
    }
    scenarios = $productionScenarios
}
Save-BenchJson -Path (Join-Path $context.ResultsDir 'server.json') -Value $productionDocument
Write-Host "Production server benchmark complete."

$baselineScenarios = @()
$baselineSpecs = @(
    @{ name = 'native-c'; executable = $nativeExe; port = [int]$ports.native_baseline; ready = 'NATIVE_BASELINE_READY'; label = 'strict-C fixed-response Winsock baseline' },
    @{ name = 'goose-raw-c'; executable = $gooseBaselineExe; port = [int]$ports.goose_baseline; ready = 'GOOSE_BASELINE_READY'; label = 'Goose tcp bindings fixed-response baseline without HTTP parser/router' }
)
foreach ($spec in $baselineSpecs) {
    foreach ($connections in $concurrencies) {
        $args = New-LoadgenArgs -Port $spec.port -Path '/plain' -Connections $connections -RequestCount $requests
        $scenario = Measure-BenchScenario `
            -Name "$($spec.name)$connections" `
            -Executable $spec.executable `
            -ServerArguments @([string]$spec.port) `
            -ReadyPattern $spec.ready `
            -LoadGenArguments $args `
            -Repetitions $Repetitions `
            -SampleIntervalMs $sampleIntervalMs `
            -SummaryMetrics $summaryMetrics
        $scenario['extra'] = [ordered]@{ workload = 'GET /plain fixed response'; server = $spec.label; concurrency = $connections }
        $baselineScenarios += $scenario
    }
    Write-Host "Checked baseline $($spec.name)"
}

$baselineDocument = [ordered]@{
    schema_version = 1
    run_id = $context.RunId
    suite = 'server-baselines'
    timestamp_utc = [DateTime]::UtcNow.ToString('o')
    metadata = $context.Metadata
    parameters = [ordered]@{
        repetitions = $Repetitions
        requests_per_run = $requests
        warmup_requests = $warmupRequests
        concurrency_values = $concurrencies
        sample_interval_ms = $sampleIntervalMs
        scope_note = 'Baselines emit a fixed 200 response after reading request headers; they intentionally omit HTTP parsing, routing, middleware, deadlines, and drain behavior. Use only for overhead comparison.'
    }
    scenarios = $baselineScenarios
}
Save-BenchJson -Path (Join-Path $context.ResultsDir 'baseline.json') -Value $baselineDocument
Write-Host "Baseline server benchmark complete: $($context.ResultsDir)"
