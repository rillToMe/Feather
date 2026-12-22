param(
    [string]$RunId = '',
    [int]$MicroRepetitions = 5,
    [int]$ServerRepetitions = 5,
    [int]$EventLoopRepetitions = 5,
    [int]$MemoryRepetitions = 3,
    [int]$VolumeConcurrency = 8,
    [switch]$IncludeSoak,
    [int]$SoakMinutes = 5,
    [int]$SoakSliceSeconds = 10,
    [int]$SoakConcurrency = 16
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\common\BenchSupport.ps1')
if ([string]::IsNullOrWhiteSpace($RunId)) {
    $RunId = New-BenchRunId
}
Write-Host "Benchmark run id: $RunId"

& (Join-Path $PSScriptRoot 'build-all.ps1')
if ($LASTEXITCODE -ne 0) { throw 'build-all failed' }
& (Join-Path $PSScriptRoot 'run-microbenchmarks.ps1') -RunId $RunId -Repetitions $MicroRepetitions
if ($LASTEXITCODE -ne 0) { throw 'microbenchmarks failed' }
& (Join-Path $PSScriptRoot 'run-server-benchmarks.ps1') -RunId $RunId -Repetitions $ServerRepetitions
if ($LASTEXITCODE -ne 0) { throw 'server benchmarks failed' }
& (Join-Path $PSScriptRoot 'run-event-loop-benchmarks.ps1') -RunId $RunId -Repetitions $EventLoopRepetitions
if ($LASTEXITCODE -ne 0) { throw 'event-loop benchmarks failed' }
& (Join-Path $PSScriptRoot 'run-memory-benchmarks.ps1') -RunId $RunId -Repetitions $MemoryRepetitions
if ($LASTEXITCODE -ne 0) { throw 'memory benchmarks failed' }
& (Join-Path $PSScriptRoot 'run-stress-scenarios.ps1') -RunId $RunId
if ($LASTEXITCODE -ne 0) { throw 'stress scenarios failed' }
& (Join-Path $PSScriptRoot 'run-stress-volume.ps1') -RunId $RunId -Concurrency $VolumeConcurrency
if ($LASTEXITCODE -ne 0) { throw 'stress volume failed' }
if ($IncludeSoak) {
    & (Join-Path $PSScriptRoot 'run-soak.ps1') -RunId $RunId -Minutes $SoakMinutes -SliceSeconds $SoakSliceSeconds -Concurrency $SoakConcurrency
    if ($LASTEXITCODE -ne 0) { throw 'soak failed' }
}
Write-Host "Benchmark run complete: $RunId"
