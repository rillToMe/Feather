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
$port = [int]$script:BenchConfig.ports.event_loop
$capacity = 64
$concurrencies = @(1, 2, 4, 8, 16, 32, 64, 128, 256)
$requests = 5000
$warmupRequests = [int]$script:BenchConfig.warmup.server_warmup_requests
$sampleIntervalMs = [int]$script:BenchConfig.server_sampling_interval_ms
$eventExe = Join-Path $script:BenchRepoRoot 'experiments\event_loop\tests\event_loop_server.exe'
if (-not (Test-Path -LiteralPath $eventExe)) {
    throw "Missing event-loop server executable: $eventExe. Run benchmarks/scripts/build-all.ps1 first."
}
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

$serverArguments = @(
    '--port', [string]$port,
    '--capacity', [string]$capacity,
    '--request-timeout', '5000',
    '--response-timeout', '5000',
    '--poll-interval', '5'
)
$scenarios = @()
foreach ($connections in $concurrencies) {
    $loadgenArgs = @(
        '--port', [string]$port,
        '--path', '/plain',
        '--connections', [string]$connections,
        '--requests', [string]$requests,
        '--warmup-requests', [string]$warmupRequests,
        '--timeout-ms', '5000'
    )
    $scenario = Measure-BenchScenario `
        -Name "event-loop-c$connections" `
        -Executable $eventExe `
        -ServerArguments $serverArguments `
        -ReadyPattern 'EVENT_SERVER_READY' `
        -LoadGenArguments $loadgenArgs `
        -Repetitions $Repetitions `
        -SampleIntervalMs $sampleIntervalMs `
        -SummaryMetrics $summaryMetrics
    $scenario['extra'] = [ordered]@{
        workload = 'GET /plain'
        server = 'experimental-event-loop'
        capacity = $capacity
        concurrency = $connections
        overflow_expected = ($connections -gt $capacity)
        scope_note = 'Experimental isolated event loop; default capacity is 64. Connections above capacity intentionally exercise overflow rejection and must not be treated as production behavior.'
    }
    $scenarios += $scenario
    Write-Host "Checked event loop c=$connections"
}

$document = [ordered]@{
    schema_version = 1
    run_id = $context.RunId
    suite = 'event-loop'
    timestamp_utc = [DateTime]::UtcNow.ToString('o')
    metadata = $context.Metadata
    parameters = [ordered]@{
        repetitions = $Repetitions
        requests_per_run = $requests
        warmup_requests = $warmupRequests
        concurrency_values = $concurrencies
        capacity = $capacity
        poll_interval_ms = 5
        sample_interval_ms = $sampleIntervalMs
        architecture_note = 'Single Goose-thread nonblocking select loop; maximum 64 connection slots; sequential production server remains the supported server.'
    }
    scenarios = $scenarios
}
Save-BenchJson -Path (Join-Path $context.ResultsDir 'event-loop.json') -Value $document
Write-Host "Event-loop benchmark complete."
