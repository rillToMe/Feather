param(
    [string]$RunId = '',
    [string]$ResultsDir = '',
    [int64[]]$Targets = @(10000, 100000, 500000, 1000000),
    [int]$Concurrency = 8
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\common\BenchServerRunner.ps1')

$context = Get-BenchRunContext -RunId $RunId -ResultsDir $ResultsDir
$productionExe = Join-Path $script:BenchRepoRoot 'benchmarks\server\bench_server.exe'
if (-not (Test-Path -LiteralPath $productionExe)) {
    throw "Missing benchmark executable: $productionExe. Run benchmarks/scripts/build-all.ps1 first."
}
$port = [int]$script:BenchConfig.ports.production_server
$outputPath = Join-Path $context.ResultsDir 'stress-volume.json'

function Save-VolumeDocument {
    param([object[]]$Runs, [object[]]$Skipped)
    $document = [ordered]@{
        schema_version = 1
        run_id = $context.RunId
        suite = 'stress-volume'
        timestamp_utc = [DateTime]::UtcNow.ToString('o')
        metadata = $context.Metadata
        parameters = [ordered]@{
            targets = $Targets
            concurrency = $Concurrency
            path = '/plain'
            method = 'GET'
            warmup_requests = 100
            timeout_ms_per_request = 5000
            latency_reservoir_capacity = 1000000
            scope_note = 'Each target runs once as a stress workload against a fresh production server; search is for failures, timeouts, recovery, and memory growth, not for best-case median scoring.'
        }
        runs = $Runs
        skipped = $Skipped
    }
    Save-BenchJson -Path $outputPath -Value $document
}

$runs = @()
$skipped = @()
$metricsOfInterest = @(
    'completed',
    'successful',
    'attempted',
    'http_errors',
    'connection_failures',
    'timeouts',
    'protocol_failures',
    'elapsed_ms',
    'completed_rps',
    'p50_ms',
    'p95_ms',
    'p99_ms',
    'max_ms',
    'latency_samples',
    'latency_samples_total',
    'latency_reservoir',
    'max_active_connections',
    'client_process.cpu_percent_one_core',
    'client_process.max_working_set_bytes',
    'client_process.max_private_bytes',
    'client_process.peak_private_bytes',
    'client_process.max_commit_bytes',
    'client_process.peak_commit_bytes',
    'server_process.cpu_percent_one_core',
    'server_process.max_working_set_bytes',
    'server_process.peak_working_set_bytes',
    'server_process.max_private_bytes',
    'server_process.peak_private_bytes',
    'server_process.max_commit_bytes',
    'server_process.peak_commit_bytes'
)

foreach ($target in $Targets) {
    $loadgenArgs = @(
        '--port', [string]$port,
        '--path', '/plain',
        '--connections', [string]$Concurrency,
        '--requests', [string]$target,
        '--warmup-requests', '100',
        '--timeout-ms', '5000'
    )
    Write-Host "Running stress volume target=$target at concurrency=$Concurrency..."
    try {
        $run = Invoke-BenchObservedLoad `
            -Executable $productionExe `
            -ServerArguments @([string]$port) `
            -ReadyPattern 'BENCH_SERVER_READY' `
            -LoadGenArguments $loadgenArgs `
            -SampleIntervalMs ([int]$script:BenchConfig.server_sampling_interval_ms) `
            -TimeoutMs 600000
        $selected = [ordered]@{}
        foreach ($metric in $metricsOfInterest) {
            if ($metric -eq 'latency_reservoir') {
                $selected[$metric] = Get-BenchNestedValue -Object $run -Path $metric
            } else {
                $selected[$metric] = Get-BenchNestedValue -Object $run -Path $metric
            }
        }
        $entry = [ordered]@{
            target_requests = $target
            status = if ($run['failure_count'] -eq 0 -and $run['successful'] -eq $target) { 'passed' } else { 'failed' }
            connection_mode = 'one request per TCP connection'
            verification = [ordered]@{
                intended_connections = $Concurrency
                max_active_connections = $run['max_active_connections']
                concurrency_verified = $run['concurrency_verified']
                total_failures = $run['failure_count']
                success_rate_percent = $run['success_rate_percent']
            }
            metrics = $selected
            loadgen_exit_code = $run['loadgen_exit_code']
            run = $run
        }
        $runs += $entry
    } catch {
        $skipped += [ordered]@{
            target_requests = $target
            status = 'incomplete'
            reason = $_.Exception.Message
        }
    }
    Save-VolumeDocument -Runs $runs -Skipped $skipped
}

Write-Host "Volume stress complete: $outputPath"
