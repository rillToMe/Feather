$ErrorActionPreference = 'Stop'

$script:BenchRepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$script:BenchCc = 'E:\Tools\msys2\clang64\bin\clang.exe'
$script:BenchConfig = Get-Content -LiteralPath (Join-Path $script:BenchRepoRoot 'benchmarks\config\benchmark-config.json') -Raw | ConvertFrom-Json

if (-not ('BenchNative.ProcessMemory' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace BenchNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_MEMORY_COUNTERS_EX {
        public uint cb;
        public uint PageFaultCount;
        public UIntPtr PeakWorkingSetSize;
        public UIntPtr WorkingSetSize;
        public UIntPtr QuotaPeakPagedPoolUsage;
        public UIntPtr QuotaPagedPoolUsage;
        public UIntPtr QuotaPeakNonPagedPoolUsage;
        public UIntPtr QuotaNonPagedPoolUsage;
        public UIntPtr PagefileUsage;
        public UIntPtr PeakPagefileUsage;
        public UIntPtr PrivateUsage;
    }

    public static class ProcessMemory {
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool K32GetProcessMemoryInfo(
            IntPtr process,
            out PROCESS_MEMORY_COUNTERS_EX counters,
            uint size
        );

        public static long[] Read(IntPtr handle) {
            PROCESS_MEMORY_COUNTERS_EX counters;
            counters.cb = (uint)Marshal.SizeOf(typeof(PROCESS_MEMORY_COUNTERS_EX));
            if (!K32GetProcessMemoryInfo(handle, out counters, counters.cb)) {
                return new long[] { 0, 0, 0, 0, 0 };
            }
            return new long[] {
                (long)counters.WorkingSetSize.ToUInt64(),
                (long)counters.PeakWorkingSetSize.ToUInt64(),
                (long)counters.PrivateUsage.ToUInt64(),
                (long)counters.PeakPagefileUsage.ToUInt64(),
                (long)counters.PagefileUsage.ToUInt64()
            };
        }
    }
}
'@
}

function Get-BenchMetadata {
    param([string]$RunId)
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $os = Get-CimInstance Win32_OperatingSystem
    $computer = Get-CimInstance Win32_ComputerSystem
    $gooseVersion = (& goose version 2>&1 | Out-String).Trim()
    $clangLine = (& $script:BenchCc --version 2>&1 | Select-Object -First 1)
    $gitCommit = ''
    $gitDirty = $false
    try {
        $gitCommit = (& git -C $script:BenchRepoRoot rev-parse HEAD 2>&1 | Out-String).Trim()
        $gitStatus = (& git -C $script:BenchRepoRoot status --porcelain 2>&1 | Out-String).Trim()
        $gitDirty = -not [string]::IsNullOrWhiteSpace($gitStatus)
    } catch { }
    return [ordered]@{
        run_id = $RunId
        timestamp_utc = [DateTime]::UtcNow.ToString('o')
        goose_version = $gooseVersion
        compiler = $script:BenchCc
        compiler_version = ($clangLine -replace '\s+', ' ').Trim()
        python = $null
        powershell_version = $PSVersionTable.PSVersion.ToString()
        os = [ordered]@{
            caption = $os.Caption
            version = $os.Version
            build = $os.BuildNumber
            architecture = $os.OSArchitecture
        }
        cpu = [ordered]@{
            model = $cpu.Name.Trim()
            physical_cores = [int]$cpu.NumberOfCores
            logical_processors = [int]$cpu.NumberOfLogicalProcessors
            max_clock_mhz = [int]$cpu.MaxClockSpeed
        }
        memory = [ordered]@{
            total_ram_bytes = [int64]$computer.TotalPhysicalMemory
            total_ram_gb = [math]::Round($computer.TotalPhysicalMemory / 1GB, 2)
            available_ram_bytes = [int64]$os.FreePhysicalMemory * 1024
            available_ram_gb = [math]::Round(($os.FreePhysicalMemory * 1024) / 1GB, 2)
        }
        build_configuration = [ordered]@{
            goose_build = 'default goose build --cc; native sidecars compiled by Goose'
            loadgen = '-std=c11 -O2 -Wall -Wextra -Werror'
            native_baseline = '-std=c11 -O2 -Wall -Wextra -Werror'
            microbenchmarks = 'Goose build with benchmarks/common QPC timer sidecar'
        }
        benchmark_configuration = $script:BenchConfig
        network = 'same-host Windows loopback only'
        git_commit = $gitCommit
        git_working_tree_dirty = $gitDirty
    }
}

function Stop-BenchProcess {
    param([System.Diagnostics.Process]$Process)
    if ($null -eq $Process) { return }
    try {
        if (-not $Process.HasExited) {
            try { $Process.Kill($true) } catch { }
            try { [void]$Process.WaitForExit(3000) } catch { }
        }
    } catch { }
    try { $Process.Dispose() } catch { }
}

function Start-BenchProcess {
    param(
        [string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = $script:BenchRepoRoot
    )
    if (-not (Test-Path -LiteralPath $FilePath)) {
        throw "Missing executable: $FilePath"
    }
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FilePath
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    foreach ($argument in $Arguments) {
        [void]$psi.ArgumentList.Add([string]$argument)
    }
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $psi
    [void]$process.Start()
    return $process
}

function Wait-BenchReady {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Pattern,
        [int]$TimeoutMs = 5000
    )
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ($true) {
        $remaining = [int]($deadline - [DateTime]::UtcNow).TotalMilliseconds
        if ($remaining -le 0) {
            throw "Timed out waiting for readiness pattern '$Pattern'"
        }
        $task = $Process.StandardOutput.ReadLineAsync()
        if (-not $task.Wait($remaining)) {
            throw "Timed out waiting for readiness pattern '$Pattern'"
        }
        $line = $task.Result
        if ($null -eq $line) {
            $stderr = $Process.StandardError.ReadToEnd()
            throw "Process stdout closed before readiness '$Pattern': $stderr"
        }
        if ($line -match $Pattern) {
            return $line
        }
    }
}

function Wait-BenchExit {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Label,
        [int]$TimeoutMs = 10000
    )
    $accumulator = Initialize-BenchProcessAccumulator -Process $Process
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $Process.HasExited) {
        if ($stopwatch.ElapsedMilliseconds -gt $TimeoutMs) {
            Stop-BenchProcess $Process
            throw "$Label timed out after $TimeoutMs ms"
        }
        Update-BenchProcessAccumulator -Accumulator $accumulator -Process $Process
        if ($Process.WaitForExit(10)) { break }
    }
    try {
        $raw = [BenchNative.ProcessMemory]::Read($Process.Handle)
        if ([int64]$raw[1] -gt $accumulator.MaxPeakWorkingSetBytes) {
            $accumulator.MaxPeakWorkingSetBytes = [int64]$raw[1]
        }
        if ([int64]$raw[3] -gt $accumulator.MaxPeakCommitBytes) {
            $accumulator.MaxPeakCommitBytes = [int64]$raw[3]
        }
    } catch { }
    $processMetrics = Complete-BenchProcessAccumulator -Accumulator $accumulator -Process $Process
    $stdout = $Process.StandardOutput.ReadToEnd()
    $stderr = $Process.StandardError.ReadToEnd()
    $exitCode = $Process.ExitCode
    $Process.Dispose()
    if ($exitCode -ne 0) {
        throw "$Label failed exit=$exitCode`nSTDOUT: $stdout`nSTDERR: $stderr"
    }
    return [pscustomobject]@{
        ExitCode = $exitCode
        StdOut = $stdout
        StdErr = $stderr
        ProcessMetrics = $processMetrics
    }
}

function Get-BenchProcessSnapshot {
    param([System.Diagnostics.Process]$Process)
    if ($null -eq $Process) { return $null }
    try {
        $Process.Refresh()
        if ($Process.HasExited) { return $null }
        $memory = [BenchNative.ProcessMemory]::Read($Process.Handle)
        return [ordered]@{
            timestamp_utc = [DateTime]::UtcNow.ToString('o')
            working_set_bytes = $memory[0]
            peak_working_set_bytes = $memory[1]
            private_bytes = $memory[2]
            commit_bytes = $memory[4]
            peak_commit_bytes = $memory[3]
            cpu_total_ms = $Process.TotalProcessorTime.TotalMilliseconds
        }
    } catch {
        return $null
    }
}

function Initialize-BenchProcessAccumulator {
    param([System.Diagnostics.Process]$Process)
    $now = [DateTime]::UtcNow
    $memory = [BenchNative.ProcessMemory]::Read($Process.Handle)
    return [pscustomobject]@{
        StartedUtc = $now
        StartedCpuMs = $Process.TotalProcessorTime.TotalMilliseconds
        MaxWorkingSetBytes = [int64]$memory[0]
        MaxPeakWorkingSetBytes = [int64]$memory[1]
        MaxPrivateBytes = [int64]$memory[2]
        MaxCommitBytes = [int64]$memory[4]
        MaxPeakCommitBytes = [int64]$memory[3]
        LastWorkingSetBytes = [int64]$memory[0]
        LastPrivateBytes = [int64]$memory[2]
        LastCommitBytes = [int64]$memory[4]
        Samples = 0
        SampleSeries = [System.Collections.ArrayList]::new()
    }
}

function Update-BenchProcessAccumulator {
    param(
        [pscustomobject]$Accumulator,
        [System.Diagnostics.Process]$Process,
        [switch]$RecordSeries
    )
    $snapshot = Get-BenchProcessSnapshot -Process $Process
    if ($null -eq $snapshot) { return }
    $Accumulator.Samples += 1
    if ($snapshot.working_set_bytes -gt $Accumulator.MaxWorkingSetBytes) {
        $Accumulator.MaxWorkingSetBytes = [int64]$snapshot.working_set_bytes
    }
    if ($snapshot.peak_working_set_bytes -gt $Accumulator.MaxPeakWorkingSetBytes) {
        $Accumulator.MaxPeakWorkingSetBytes = [int64]$snapshot.peak_working_set_bytes
    }
    if ($snapshot.private_bytes -gt $Accumulator.MaxPrivateBytes) {
        $Accumulator.MaxPrivateBytes = [int64]$snapshot.private_bytes
    }
    if ($snapshot.commit_bytes -gt $Accumulator.MaxCommitBytes) {
        $Accumulator.MaxCommitBytes = [int64]$snapshot.commit_bytes
    }
    if ($snapshot.peak_commit_bytes -gt $Accumulator.MaxPeakCommitBytes) {
        $Accumulator.MaxPeakCommitBytes = [int64]$snapshot.peak_commit_bytes
    }
    $Accumulator.LastWorkingSetBytes = [int64]$snapshot.working_set_bytes
    $Accumulator.LastPrivateBytes = [int64]$snapshot.private_bytes
    $Accumulator.LastCommitBytes = [int64]$snapshot.commit_bytes
    if ($RecordSeries) {
        [void]$Accumulator.SampleSeries.Add([ordered]@{
            timestamp_utc = $snapshot.timestamp_utc
            working_set_bytes = $snapshot.working_set_bytes
            private_bytes = $snapshot.private_bytes
            commit_bytes = $snapshot.commit_bytes
            cpu_total_ms = [math]::Round($snapshot.cpu_total_ms, 3)
        })
    }
}

function Complete-BenchProcessAccumulator {
    param(
        [pscustomobject]$Accumulator,
        [System.Diagnostics.Process]$Process
    )
    $endUtc = [DateTime]::UtcNow
    $endCpuMs = 0.0
    try {
        $Process.Refresh()
        $endCpuMs = $Process.TotalProcessorTime.TotalMilliseconds
    } catch { }
    $wallMs = [math]::Max(0.001, ($endUtc - $Accumulator.StartedUtc).TotalMilliseconds)
    $cpuMs = [math]::Max(0.0, $endCpuMs - $Accumulator.StartedCpuMs)
    $logical = $script:BenchLogicalProcessors
    if ($logical -le 0) { $logical = 1 }
    return [ordered]@{
        wall_ms = [math]::Round($wallMs, 3)
        cpu_time_ms = [math]::Round($cpuMs, 3)
        cpu_percent_one_core = [math]::Round(($cpuMs / $wallMs) * 100.0, 2)
        cpu_percent_total = [math]::Round(($cpuMs / ($wallMs * $logical)) * 100.0, 2)
        samples = $Accumulator.Samples
        max_working_set_bytes = $Accumulator.MaxWorkingSetBytes
        peak_working_set_bytes = $Accumulator.MaxPeakWorkingSetBytes
        max_private_bytes = $Accumulator.MaxPrivateBytes
        peak_private_bytes = $Accumulator.MaxPrivateBytes
        max_commit_bytes = $Accumulator.MaxCommitBytes
        peak_commit_bytes = $Accumulator.MaxPeakCommitBytes
        last_working_set_bytes = $Accumulator.LastWorkingSetBytes
        last_private_bytes = $Accumulator.LastPrivateBytes
        last_commit_bytes = $Accumulator.LastCommitBytes
        sample_series = @($Accumulator.SampleSeries)
    }
}

$script:BenchLogicalProcessors = [int](Get-CimInstance Win32_Processor | Select-Object -First 1).NumberOfLogicalProcessors

function Invoke-BenchLoadGen {
    param(
        [string[]]$LoadGenArguments,
        [System.Diagnostics.Process]$ServerProcess,
        [int]$SampleIntervalMs = 25,
        [int]$TimeoutMs = 600000,
        [switch]$RecordMemorySeries
    )
    $loadgen = Join-Path $script:BenchRepoRoot 'benchmarks\loadgen\loadgen.exe'
    $startedUtc = [DateTime]::UtcNow.ToString('o')
    $serverAccumulator = $null
    if ($null -ne $ServerProcess) {
        $serverAccumulator = Initialize-BenchProcessAccumulator -Process $ServerProcess
    }
    $clientProcess = Start-BenchProcess -FilePath $loadgen -Arguments $LoadGenArguments
    $clientAccumulator = Initialize-BenchProcessAccumulator -Process $clientProcess
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $clientProcess.HasExited) {
        if ($stopwatch.ElapsedMilliseconds -gt $TimeoutMs) {
            Stop-BenchProcess $clientProcess
            throw "loadgen timed out after $TimeoutMs ms: $($LoadGenArguments -join ' ')"
        }
        if ($null -ne $serverAccumulator) {
            Update-BenchProcessAccumulator -Accumulator $serverAccumulator -Process $ServerProcess -RecordSeries:$RecordMemorySeries
        }
        Update-BenchProcessAccumulator -Accumulator $clientAccumulator -Process $clientProcess -RecordSeries:$RecordMemorySeries
        if ($clientProcess.WaitForExit($SampleIntervalMs)) { break }
    }
    $stdout = $clientProcess.StandardOutput.ReadToEnd()
    $stderr = $clientProcess.StandardError.ReadToEnd()
    $exitCode = $clientProcess.ExitCode
    $clientMetrics = Complete-BenchProcessAccumulator -Accumulator $clientAccumulator -Process $clientProcess
    $clientProcess.Dispose()
    if ($null -ne $serverAccumulator) {
        Update-BenchProcessAccumulator -Accumulator $serverAccumulator -Process $ServerProcess -RecordSeries:$RecordMemorySeries
    }
    $serverMetrics = if ($null -ne $serverAccumulator) {
        Complete-BenchProcessAccumulator -Accumulator $serverAccumulator -Process $ServerProcess
    } else { $null }
    if ($exitCode -ne 0 -and $exitCode -ne 3) {
        throw "loadgen failed exit=$exitCode args=$($LoadGenArguments -join ' ')`nSTDOUT: $stdout`nSTDERR: $stderr"
    }
    $line = ($stdout -split "`r?`n" | Where-Object { $_ -match '^\s*\{' } | Select-Object -Last 1)
    if (-not $line) {
        throw "loadgen produced no JSON result: $stdout $stderr"
    }
    $result = $line | ConvertFrom-Json -AsHashtable
    $result['started_utc'] = $startedUtc
    $result['finished_utc'] = [DateTime]::UtcNow.ToString('o')
    $result['client_process'] = $clientMetrics
    $result['server_process'] = $serverMetrics
    $result['loadgen_exit_code'] = $exitCode
    if (-not [string]::IsNullOrWhiteSpace($stderr)) {
        $result['client_stderr'] = $stderr.Trim()
    }
    return $result
}

function Get-BenchPercentile {
    param([double[]]$Values, [double]$Percentile)
    if ($null -eq $Values -or $Values.Count -eq 0) { return 0.0 }
    $sorted = @($Values | Sort-Object)
    $index = [int][math]::Ceiling(($Percentile / 100.0) * $sorted.Count) - 1
    if ($index -lt 0) { $index = 0 }
    if ($index -ge $sorted.Count) { $index = $sorted.Count - 1 }
    return [double]$sorted[$index]
}

function Get-BenchMedian {
    param([double[]]$Values)
    if ($null -eq $Values -or $Values.Count -eq 0) { return 0.0 }
    $sorted = @($Values | Sort-Object)
    if (($sorted.Count % 2) -eq 0) {
        $upper = [int]($sorted.Count / 2)
        return ([double]$sorted[$upper - 1] + [double]$sorted[$upper]) / 2.0
    }
    return [double]$sorted[([int](($sorted.Count - 1) / 2))]
}

function Get-BenchSummaryStats {
    param([double[]]$Values)
    if ($null -eq $Values -or $Values.Count -eq 0) {
        return [ordered]@{ count = 0; median = 0.0; min = 0.0; max = 0.0 }
    }
    return [ordered]@{
        count = $Values.Count
        median = [math]::Round((Get-BenchMedian -Values $Values), 3)
        min = [math]::Round(($Values | Measure-Object -Minimum).Minimum, 3)
        max = [math]::Round(($Values | Measure-Object -Maximum).Maximum, 3)
    }
}

function Save-BenchJson {
    param([string]$Path, [object]$Value)
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) {
        [void][System.IO.Directory]::CreateDirectory($directory)
    }
    $json = $Value | ConvertTo-Json -Depth 30
    [System.IO.File]::WriteAllText($Path, $json + "`n", [System.Text.UTF8Encoding]::new($false))
}

function New-BenchRunId {
    return [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')
}

function Get-BenchServerSnapshotSummary {
    param([System.Diagnostics.Process]$Process)
    $snapshot = Get-BenchProcessSnapshot -Process $Process
    if ($null -eq $snapshot) { return $null }
    return [ordered]@{
        working_set_bytes = $snapshot.working_set_bytes
        peak_working_set_bytes = $snapshot.peak_working_set_bytes
        private_bytes = $snapshot.private_bytes
        commit_bytes = $snapshot.commit_bytes
        peak_commit_bytes = $snapshot.peak_commit_bytes
        cpu_total_ms = [math]::Round($snapshot.cpu_total_ms, 3)
    }
}
