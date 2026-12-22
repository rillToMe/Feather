param(
    [string]$RunId = '',
    [string]$ResultsDir = '',
    [int]$Repetitions = 3
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\common\BenchServerRunner.ps1')

$context = Get-BenchRunContext -RunId $RunId -ResultsDir $ResultsDir
$ports = $script:BenchConfig.ports
$sampleIntervalMs = [int]$script:BenchConfig.server_sampling_interval_ms
$productionExe = Join-Path $script:BenchRepoRoot 'benchmarks\server\bench_server.exe'
$eventExe = Join-Path $script:BenchRepoRoot 'experiments\event_loop\tests\event_loop_server.exe'
$nativeExe = Join-Path $script:BenchRepoRoot 'benchmarks\baseline\native_server.exe'
$gooseBaselineExe = Join-Path $script:BenchRepoRoot 'benchmarks\baseline\goose_server.exe'
foreach ($required in @($productionExe, $eventExe, $nativeExe, $gooseBaselineExe)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "Missing benchmark executable: $required. Run benchmarks/scripts/build-all.ps1 first."
    }
}
$summaryMetrics = @(
    'completed_rps',
    'failure_count',
    'max_active_connections',
    'latency_avg_ms',
    'p95_ms',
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
    'server_process.peak_commit_bytes',
    'server_process.last_working_set_bytes',
    'server_process.last_private_bytes',
    'server_process.last_commit_bytes'
)

function Get-IdleMemorySnapshot {
    param([string]$Name, [string]$Executable, [string[]]$Arguments, [string]$ReadyPattern)
    $process = Start-BenchProcess -FilePath $Executable -Arguments $Arguments
    try {
        $readyLine = Wait-BenchReady -Process $process -Pattern $ReadyPattern -TimeoutMs 10000
        $elapsed = 0
        while ($elapsed -lt 250) {
            Start-Sleep -Milliseconds 50
            $elapsed += 50
        }
        $snapshot = Get-BenchServerSnapshotSummary -Process $process
        return [ordered]@{
            name = $Name
            server_executable = $Executable
            server_arguments = @($Arguments)
            ready_line = $readyLine
            idle_snapshot = $snapshot
        }
    } finally {
        Stop-BenchProcess $process
    }
}

$eventArgs = @(
    '--port', [string]$ports.event_loop,
    '--capacity', '64',
    '--request-timeout', '5000',
    '--response-timeout', '5000',
    '--poll-interval', '5'
)
$idleSnapshots = @(
    Get-IdleMemorySnapshot -Name 'production-idle' -Executable $productionExe -Arguments @([string]$ports.production_server) -ReadyPattern 'BENCH_SERVER_READY'
    Get-IdleMemorySnapshot -Name 'event-loop-idle' -Executable $eventExe -Arguments $eventArgs -ReadyPattern 'EVENT_SERVER_READY'
    Get-IdleMemorySnapshot -Name 'native-baseline-idle' -Executable $nativeExe -Arguments @([string]$ports.native_baseline) -ReadyPattern 'NATIVE_BASELINE_READY'
    Get-IdleMemorySnapshot -Name 'goose-baseline-idle' -Executable $gooseBaselineExe -Arguments @([string]$ports.goose_baseline) -ReadyPattern 'GOOSE_BASELINE_READY'
)

$scenarios = @()
$specs = @(
    @{
        name = 'production-plain-c16-5000'
        executable = $productionExe
        serverArgs = @([string]$ports.production_server)
        ready = 'BENCH_SERVER_READY'
        loadgen = @('--port', [string]$ports.production_server, '--path', '/plain', '--connections', '16', '--requests', '5000', '--warmup-requests', '100', '--timeout-ms', '5000')
        description = 'production GET /plain, 16 connections, 5000 requests'
    },
    @{
        name = 'production-echo4096-c32-1000'
        executable = $productionExe
        serverArgs = @([string]$ports.production_server)
        ready = 'BENCH_SERVER_READY'
        loadgen = @('--port', [string]$ports.production_server, '--path', '/echo', '--method', 'POST', '--body-bytes', '4096', '--connections', '32', '--requests', '1000', '--warmup-requests', '50', '--timeout-ms', '5000')
        description = 'production POST /echo 4096-byte body, 32 connections, 1000 requests'
    },
    @{
        name = 'production-echo8192-c32-1000'
        executable = $productionExe
        serverArgs = @([string]$ports.production_server)
        ready = 'BENCH_SERVER_READY'
        loadgen = @('--port', [string]$ports.production_server, '--path', '/echo', '--method', 'POST', '--body-bytes', '8192', '--connections', '32', '--requests', '1000', '--warmup-requests', '50', '--timeout-ms', '5000')
        description = 'production POST /echo maximum 8192-byte body, 32 connections, 1000 requests'
    },
    @{
        name = 'production-json-c256-2000'
        executable = $productionExe
        serverArgs = @([string]$ports.production_server)
        ready = 'BENCH_SERVER_READY'
        loadgen = @('--port', [string]$ports.production_server, '--path', '/json', '--connections', '256', '--requests', '2000', '--warmup-requests', '100', '--timeout-ms', '5000')
        description = 'production GET /json at 256 client connections to capture client/server queue memory'
    },
    @{
        name = 'event-loop-plain-c64-5000'
        executable = $eventExe
        serverArgs = $eventArgs
        ready = 'EVENT_SERVER_READY'
        loadgen = @('--port', [string]$ports.event_loop, '--path', '/plain', '--connections', '64', '--requests', '5000', '--warmup-requests', '100', '--timeout-ms', '5000')
        description = 'experimental event loop GET /plain at full 64-slot capacity, 5000 requests'
    },
    @{
        name = 'native-baseline-plain-c16-5000'
        executable = $nativeExe
        serverArgs = @([string]$ports.native_baseline)
        ready = 'NATIVE_BASELINE_READY'
        loadgen = @('--port', [string]$ports.native_baseline, '--path', '/plain', '--connections', '16', '--requests', '5000', '--warmup-requests', '100', '--timeout-ms', '5000')
        description = 'native fixed-response baseline GET /plain, 16 connections, 5000 requests'
    },
    @{
        name = 'goose-baseline-plain-c16-5000'
        executable = $gooseBaselineExe
        serverArgs = @([string]$ports.goose_baseline)
        ready = 'GOOSE_BASELINE_READY'
        loadgen = @('--port', [string]$ports.goose_baseline, '--path', '/plain', '--connections', '16', '--requests', '5000', '--warmup-requests', '100', '--timeout-ms', '5000')
        description = 'Goose raw tcp fixed-response baseline GET /plain, 16 connections, 5000 requests'
    }
)
foreach ($spec in $specs) {
    $scenario = Measure-BenchScenario `
        -Name $spec.name `
        -Executable $spec.executable `
        -ServerArguments $spec.serverArgs `
        -ReadyPattern $spec.ready `
        -LoadGenArguments $spec.loadgen `
        -Repetitions $Repetitions `
        -SampleIntervalMs $sampleIntervalMs `
        -RecordMemorySeries `
        -SummaryMetrics $summaryMetrics
    $scenario['extra'] = [ordered]@{ description = $spec.description }
    $scenarios += $scenario
    Write-Host "Checked memory scenario $($spec.name)"
}

$document = [ordered]@{
    schema_version = 1
    run_id = $context.RunId
    suite = 'memory'
    timestamp_utc = [DateTime]::UtcNow.ToString('o')
    metadata = $context.Metadata
    parameters = [ordered]@{
        repetitions = $Repetitions
        sample_interval_ms = $sampleIntervalMs
        process_memory_sources = 'Win32 K32GetProcessMemoryInfo via benchmarks/common/BenchSupport.ps1'
        field_mapping = [ordered]@{
            working_set_bytes = 'PROCESS_MEMORY_COUNTERS_EX.WorkingSetSize'
            peak_working_set_bytes = 'PROCESS_MEMORY_COUNTERS_EX.PeakWorkingSetSize'
            max_private_bytes = 'maximum sampled PROCESS_MEMORY_COUNTERS_EX.PrivateUsage'
            peak_private_bytes = 'alias of max_private_bytes; Windows reports no lifetime PrivateUsage peak in PROCESS_MEMORY_COUNTERS_EX'
            max_commit_bytes = 'maximum sampled PROCESS_MEMORY_COUNTERS_EX.PagefileUsage'
            peak_commit_bytes = 'PROCESS_MEMORY_COUNTERS_EX.PeakPagefileUsage'
        }
        scope_note = 'Client and server process counters are recorded separately. Startup snapshot is after readiness before load; workload peak includes process lifetime peak reported by Windows.'
    }
    idle_processes = $idleSnapshots
    scenarios = $scenarios
}
Save-BenchJson -Path (Join-Path $context.ResultsDir 'memory.json') -Value $document
Write-Host "Memory benchmark complete."
