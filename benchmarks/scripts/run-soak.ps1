param(
    [string]$RunId = '',
    [string]$ResultsDir = '',
    [int]$Minutes = 5,
    [int]$Seconds = 0,
    [int]$SliceSeconds = 10,
    [int]$Concurrency = 16
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\common\BenchServerRunner.ps1')

$context = Get-BenchRunContext -RunId $RunId -ResultsDir $ResultsDir
$productionExe = Join-Path $script:BenchRepoRoot 'benchmarks\server\bench_server.exe'
if (-not (Test-Path -LiteralPath $productionExe)) {
    throw "Missing benchmark executable: $productionExe. Run benchmarks/scripts/build-all.ps1 first."
}
if ($Seconds -gt 0) {
    $durationSeconds = $Seconds
    $outputSuffix = "${Seconds}s"
} else {
    $durationSeconds = $Minutes * 60
    $outputSuffix = "${Minutes}m"
}
if ($durationSeconds -lt $SliceSeconds) {
    $SliceSeconds = $durationSeconds
}
$port = [int]$script:BenchConfig.ports.production_server
$outputPath = Join-Path $context.ResultsDir "soak-$outputSuffix.json"

$workloads = @(
    @{ name = 'plain'; args = @('--path', '/plain', '--method', 'GET') },
    @{ name = 'json'; args = @('--path', '/json', '--method', 'GET') },
    @{ name = 'param'; args = @('--path', '/users/123', '--method', 'GET') },
    @{ name = 'query'; args = @('--path', '/search?q=feather&limit=10&sort=name', '--method', 'GET') },
    @{ name = 'echo256'; args = @('--path', '/echo', '--method', 'POST', '--body-bytes', '256') },
    @{ name = 'headers8'; args = @('--path', '/json', '--method', 'GET', '--header-count', '8') }
)

function Save-SoakDocument {
    param(
        [object[]]$Slices,
        [object[]]$ServerSeries,
        [object[]]$ClientSeries,
        [object]$StartSnapshot,
        [object]$EndSnapshot,
        [string]$StatusNote
    )
    $totalAttempted = [int64]0
    $totalCompleted = [int64]0
    $totalSuccessful = [int64]0
    $totalFailures = [int64]0
    foreach ($slice in $Slices) {
        $totalAttempted += [int64]$slice.attempted
        $totalCompleted += [int64]$slice.completed
        $totalSuccessful += [int64]$slice.successful
        $totalFailures += [int64]$slice.failure_count
    }
    $finalElapsedMs = 0.0
    foreach ($slice in $Slices) { $finalElapsedMs += [double]$slice.elapsed_ms }
    $serverPeakWorking = 0
    $serverMaxPrivate = 0
    $serverMaxCommit = 0
    $serverPeakCommit = 0
    foreach ($slice in $Slices) {
        if ([double]$slice.server_max_working_set_bytes -gt $serverPeakWorking) { $serverPeakWorking = [int64]$slice.server_max_working_set_bytes }
        if ([double]$slice.server_max_private_bytes -gt $serverMaxPrivate) { $serverMaxPrivate = [int64]$slice.server_max_private_bytes }
        if ([double]$slice.server_max_commit_bytes -gt $serverMaxCommit) { $serverMaxCommit = [int64]$slice.server_max_commit_bytes }
        if ([double]$slice.server_peak_commit_bytes -gt $serverPeakCommit) { $serverPeakCommit = [int64]$slice.server_peak_commit_bytes }
    }
    $capped = [math]::Min([double]$durationSeconds, ($finalElapsedMs / 1000.0))
    $document = [ordered]@{
        schema_version = 1
        run_id = $context.RunId
        suite = 'soak'
        timestamp_utc = [DateTime]::UtcNow.ToString('o')
        metadata = $context.Metadata
        parameters = [ordered]@{
            requested_minutes = $Minutes
            requested_seconds_override = $Seconds
            effective_duration_seconds = $durationSeconds
            slice_seconds = $SliceSeconds
            concurrency = $Concurrency
            workload_rotation = @($workloads | ForEach-Object { $_.name })
            sample_interval_ms = 1000
            notes = 'Mixed-workload soak; server process stays alive across slices; each slice uses a new loadgen process and duration mode after one initial warm-up.'
        }
        result = [ordered]@{
            status = if ($StatusNote -eq 'completed' -and $totalFailures -eq 0 -and $totalSuccessful -gt 0) { 'passed' } elseif ($StatusNote -eq 'completed') { 'failed' } else { $StatusNote }
            target_duration_seconds = $durationSeconds
            measured_elapsed_seconds = [math]::Round($finalElapsedMs / 1000.0, 3)
            total_attempted = $totalAttempted
            total_completed = $totalCompleted
            total_successful = $totalSuccessful
            total_failures = $totalFailures
            throughput_completed_rps = if ($finalElapsedMs -gt 0) { [math]::Round($totalCompleted * 1000.0 / $finalElapsedMs, 3) } else { 0.0 }
            slice_count = $Slices.Count
            server_start_snapshot = $StartSnapshot
            server_end_snapshot = $EndSnapshot
            server_max_working_set_bytes_during_slices = $serverPeakWorking
            server_max_private_bytes_during_slices = $serverMaxPrivate
            server_max_commit_bytes_during_slices = $serverMaxCommit
            server_peak_commit_bytes_reported_by_windows = $serverPeakCommit
            server_working_set_growth_bytes = if ($null -ne $StartSnapshot -and $null -ne $EndSnapshot) { [int64]$EndSnapshot.working_set_bytes - [int64]$StartSnapshot.working_set_bytes } else { 0 }
            server_private_growth_bytes = if ($null -ne $StartSnapshot -and $null -ne $EndSnapshot) { [int64]$EndSnapshot.private_bytes - [int64]$StartSnapshot.private_bytes } else { 0 }
            server_commit_growth_bytes = if ($null -ne $StartSnapshot -and $null -ne $EndSnapshot) { [int64]$EndSnapshot.commit_bytes - [int64]$StartSnapshot.commit_bytes } else { 0 }
        }
        slices = $Slices
        server_memory_series = $ServerSeries
        client_memory_series = $ClientSeries
    }
    Save-BenchJson -Path $outputPath -Value $document
}

$server = Start-BenchProcess -FilePath $productionExe -Arguments @([string]$port)
$slices = @()
$serverSeries = @()
$clientSeries = @()
$startSnapshot = $null
$endSnapshot = $null
$statusNote = 'incomplete'
try {
    $readyLine = Wait-BenchReady -Process $server -Pattern 'BENCH_SERVER_READY' -TimeoutMs 10000
    $startSnapshot = Get-BenchServerSnapshotSummary -Process $server
    $warmup = Invoke-BenchLoadGen `
        -LoadGenArguments @('--port', [string]$port, '--path', '/plain', '--connections', [string]$Concurrency, '--requests', '500', '--warmup-requests', '100', '--timeout-ms', '5000') `
        -ServerProcess $server
    $warmupFailures = $warmup['http_errors'] + $warmup['connection_failures'] + $warmup['timeouts'] + $warmup['protocol_failures']
    if ($warmupFailures -ne 0) {
        $statusNote = 'warmup-failed'
    }
    $elapsedSeconds = 0.0
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $sliceIndex = 0
    while ($elapsedSeconds -lt $durationSeconds) {
        $remainingMs = [int](($durationSeconds - $elapsedSeconds) * 1000)
        $sliceMs = [math]::Min($SliceSeconds * 1000, $remainingMs)
        if ($sliceMs -le 0) { break }
        $workload = $workloads[$sliceIndex % $workloads.Count]
        $loadgenArgs = @(
            '--port', [string]$port,
            '--connections', [string]$Concurrency,
            '--duration-ms', [string]$sliceMs,
            '--warmup-ms', '0',
            '--timeout-ms', '5000'
        ) + $workload.args
        $sliceResult = Invoke-BenchLoadGen `
            -LoadGenArguments $loadgenArgs `
            -ServerProcess $server `
            -SampleIntervalMs 1000 `
            -TimeoutMs ($sliceMs + 60000) `
            -RecordMemorySeries
        $clientProcess = $sliceResult['client_process']
        $serverProcess = $sliceResult['server_process']
        $failureCount = $sliceResult['http_errors'] + $sliceResult['connection_failures'] + $sliceResult['timeouts'] + $sliceResult['protocol_failures']
        $slices += [ordered]@{
            slice = ($sliceIndex + 1)
            workload = $workload.name
            loadgen_arguments = $loadgenArgs
            attempted = $sliceResult['attempted']
            completed = $sliceResult['completed']
            successful = $sliceResult['successful']
            failure_count = $failureCount
            elapsed_ms = $sliceResult['elapsed_ms']
            completed_rps = $sliceResult['completed_rps']
            latency_avg_ms = $sliceResult['latency_avg_ms']
            p50_ms = $sliceResult['p50_ms']
            p95_ms = $sliceResult['p95_ms']
            p99_ms = $sliceResult['p99_ms']
            max_ms = $sliceResult['max_ms']
            max_active_connections = $sliceResult['max_active_connections']
            loadgen_exit_code = $sliceResult['loadgen_exit_code']
            server_max_working_set_bytes = $serverProcess['max_working_set_bytes']
            server_peak_working_set_bytes = $serverProcess['peak_working_set_bytes']
            server_max_private_bytes = $serverProcess['max_private_bytes']
            server_max_commit_bytes = $serverProcess['max_commit_bytes']
            server_peak_commit_bytes = $serverProcess['peak_commit_bytes']
            server_cpu_percent_one_core = $serverProcess['cpu_percent_one_core']
            client_max_working_set_bytes = $clientProcess['max_working_set_bytes']
            client_max_private_bytes = $clientProcess['max_private_bytes']
            client_max_commit_bytes = $clientProcess['max_commit_bytes']
            client_cpu_percent_one_core = $clientProcess['cpu_percent_one_core']
        }
        foreach ($point in @($serverProcess['sample_series'])) {
            $serverSeries += [ordered]@{
                timestamp_utc = $point['timestamp_utc']
                working_set_bytes = $point['working_set_bytes']
                private_bytes = $point['private_bytes']
                commit_bytes = $point['commit_bytes']
                cpu_total_ms = $point['cpu_total_ms']
            }
        }
        foreach ($point in @($clientProcess['sample_series'])) {
            $clientSeries += [ordered]@{
                timestamp_utc = $point['timestamp_utc']
                working_set_bytes = $point['working_set_bytes']
                private_bytes = $point['private_bytes']
                commit_bytes = $point['commit_bytes']
                cpu_total_ms = $point['cpu_total_ms']
            }
        }
        $sliceIndex += 1
        $elapsedSeconds = $stopwatch.Elapsed.TotalSeconds
        $statusNote = 'running'
        Save-SoakDocument -Slices $slices -ServerSeries $serverSeries -ClientSeries $clientSeries -StartSnapshot $startSnapshot -EndSnapshot (Get-BenchServerSnapshotSummary -Process $server) -StatusNote $statusNote
        Write-Host ("Soak slice {0}: {1} completed={2} failures={3} elapsed={4:F1}s" -f $sliceIndex, $workload.name, $sliceResult['completed'], $failureCount, $elapsedSeconds)
    }
    $endSnapshot = Get-BenchServerSnapshotSummary -Process $server
    $statusNote = if (-not $server.HasExited) { 'completed' } else { 'server-exited-during-soak' }
} catch {
    $statusNote = "error: $($_.Exception.Message)"
    $endSnapshot = Get-BenchServerSnapshotSummary -Process $server
    throw
} finally {
    if ($slices.Count -gt 0 -or $statusNote -eq 'error') {
        Save-SoakDocument -Slices $slices -ServerSeries $serverSeries -ClientSeries $clientSeries -StartSnapshot $startSnapshot -EndSnapshot $endSnapshot -StatusNote $statusNote
    }
    Stop-BenchProcess $server
}
Write-Host "Soak complete: $outputPath"
