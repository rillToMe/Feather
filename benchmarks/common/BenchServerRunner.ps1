. (Join-Path $PSScriptRoot 'BenchSupport.ps1')

function Get-BenchRunContext {
    param(
        [string]$RunId,
        [string]$ResultsDir
    )
    if ([string]::IsNullOrWhiteSpace($RunId)) {
        $RunId = New-BenchRunId
    }
    if ([string]::IsNullOrWhiteSpace($ResultsDir)) {
        $ResultsDir = Join-Path $script:BenchRepoRoot "benchmarks\results\$RunId"
    }
    [void][System.IO.Directory]::CreateDirectory($ResultsDir)
    $metadataPath = Join-Path $ResultsDir 'metadata.json'
    if (-not (Test-Path -LiteralPath $metadataPath)) {
        Save-BenchJson -Path $metadataPath -Value (Get-BenchMetadata -RunId $RunId)
    }
    $metadata = Get-Content -LiteralPath $metadataPath -Raw | ConvertFrom-Json -AsHashtable
    return [pscustomobject]@{
        RunId = $RunId
        ResultsDir = $ResultsDir
        MetadataPath = $metadataPath
        Metadata = $metadata
    }
}

function Get-BenchNestedValue {
    param([object]$Object, [string]$Path)
    $current = $Object
    foreach ($part in ($Path -split '\.')) {
        if ($null -eq $current) { return $null }
        if ($current -is [System.Collections.IDictionary]) {
            if (-not $current.Contains($part)) { return $null }
            $current = $current[$part]
        } else {
            $property = $current.PSObject.Properties[$part]
            if ($null -eq $property) { return $null }
            $current = $property.Value
        }
    }
    return $current
}

function Invoke-BenchObservedLoad {
    param(
        [string]$Executable,
        [string[]]$ServerArguments,
        [string]$ReadyPattern,
        [string[]]$LoadGenArguments,
        [int]$SampleIntervalMs = 25,
        [int]$TimeoutMs = 600000,
        [switch]$RecordMemorySeries
    )
    $serverProcess = Start-BenchProcess -FilePath $Executable -Arguments $ServerArguments
    try {
        $readyLine = Wait-BenchReady -Process $serverProcess -Pattern $ReadyPattern -TimeoutMs 10000
        $idleSnapshot = Get-BenchServerSnapshotSummary -Process $serverProcess
        $result = Invoke-BenchLoadGen `
            -LoadGenArguments $LoadGenArguments `
            -ServerProcess $serverProcess `
            -SampleIntervalMs $SampleIntervalMs `
            -TimeoutMs $TimeoutMs `
            -RecordMemorySeries:$RecordMemorySeries
        $result['server_executable'] = $Executable
        $result['server_arguments'] = @($ServerArguments)
        $result['server_ready_line'] = $readyLine
        $result['server_idle_snapshot'] = $idleSnapshot
        $failures = [int64]$result['http_errors'] + [int64]$result['connection_failures'] + [int64]$result['timeouts'] + [int64]$result['protocol_failures']
        $result['failure_count'] = $failures
        $result['success_rate_percent'] = if ([int64]$result['attempted'] -gt 0) {
            [math]::Round(([double]$result['successful'] / [double]$result['attempted']) * 100.0, 4)
        } else { 0.0 }
        $result['concurrency_verified'] = ([int]$result['max_active_connections'] -eq [int]$result['connections'])
        $clientCpu = [double](Get-BenchNestedValue -Object $result -Path 'client_process.cpu_percent_one_core')
        $serverCpu = [double](Get-BenchNestedValue -Object $result -Path 'server_process.cpu_percent_one_core')
        $result['client_cpu_percent_one_core'] = $clientCpu
        $result['server_cpu_percent_one_core'] = $serverCpu
        $result['client_bottleneck_suspected'] = ($clientCpu -ge 80.0)
        $result['server_bottleneck_suspected'] = ($serverCpu -ge 80.0)
        return $result
    } finally {
        Stop-BenchProcess $serverProcess
    }
}

function Measure-BenchScenario {
    param(
        [string]$Name,
        [string]$Executable,
        [string[]]$ServerArguments,
        [string]$ReadyPattern,
        [string[]]$LoadGenArguments,
        [int]$Repetitions,
        [int]$SampleIntervalMs = 25,
        [int]$TimeoutMs = 600000,
        [switch]$RecordMemorySeries,
        [string[]]$SummaryMetrics,
        [System.Collections.IDictionary]$Metadata = $null
    )
    $runs = @()
    for ($repetition = 1; $repetition -le $Repetitions; $repetition++) {
        $run = Invoke-BenchObservedLoad `
            -Executable $Executable `
            -ServerArguments $ServerArguments `
            -ReadyPattern $ReadyPattern `
            -LoadGenArguments $LoadGenArguments `
            -SampleIntervalMs $SampleIntervalMs `
            -TimeoutMs $TimeoutMs `
            -RecordMemorySeries:$RecordMemorySeries
        $run['repetition'] = $repetition
        $runs += $run
    }
    $summary = [ordered]@{}
    foreach ($metricPath in $SummaryMetrics) {
        $values = @()
        foreach ($run in $runs) {
            $value = Get-BenchNestedValue -Object $run -Path $metricPath
            if ($null -ne $value) {
                $values += [double]$value
            }
        }
        if ($values.Count -gt 0) {
            $stats = Get-BenchSummaryStats -Values $values
            $stats['values'] = $values
            if ([double]$stats.median -ne 0.0) {
                $stats['spread_percent_of_median'] = [math]::Round((([double]$stats.max - [double]$stats.min) / [double]$stats.median) * 100.0, 3)
            } else {
                $stats['spread_percent_of_median'] = 0.0
            }
            $summary[$metricPath] = $stats
        }
    }
    $totalAttempted = [int64]0
    $totalSuccessful = [int64]0
    $totalFailures = [int64]0
    $clientBottleneckRuns = 0
    $serverBottleneckRuns = 0
    $concurrencyVerifiedRuns = 0
    foreach ($run in $runs) {
        $totalAttempted += [int64]$run['attempted']
        $totalSuccessful += [int64]$run['successful']
        $totalFailures += [int64]$run['failure_count']
        if ($run['client_bottleneck_suspected']) { $clientBottleneckRuns += 1 }
        if ($run['server_bottleneck_suspected']) { $serverBottleneckRuns += 1 }
        if ($run['concurrency_verified']) { $concurrencyVerifiedRuns += 1 }
    }
    return [ordered]@{
        name = $Name
        server_executable = $Executable
        server_arguments = @($ServerArguments)
        loadgen_arguments = @($LoadGenArguments)
        repetitions = $Repetitions
        sample_interval_ms = $SampleIntervalMs
        extra = $Metadata
        verification = [ordered]@{
            intended_connections = if ($runs.Count -gt 0) { [int]$runs[0]['connections'] } else { 0 }
            concurrency_verified_runs = $concurrencyVerifiedRuns
            client_bottleneck_runs = $clientBottleneckRuns
            server_bottleneck_runs = $serverBottleneckRuns
            total_attempted = $totalAttempted
            total_successful = $totalSuccessful
            total_failures = $totalFailures
        }
        summary = $summary
        runs = $runs
    }
}
