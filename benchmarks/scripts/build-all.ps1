$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\common\BenchSupport.ps1')

$root = $script:BenchRepoRoot
$cc = $script:BenchCc

$nativeOutputs = @(
    @{ source = 'benchmarks\loadgen\loadgen.c'; output = 'benchmarks\loadgen\loadgen.exe' },
    @{ source = 'benchmarks\baseline\native_server.c'; output = 'benchmarks\baseline\native_server.exe' }
)
foreach ($item in $nativeOutputs) {
    $sourcePath = Join-Path $root $item.source
    $outputPath = Join-Path $root $item.output
    Write-Host "Compiling $($item.source)"
    & $cc -std=c11 -O2 -Wall -Wextra -Werror $sourcePath -lws2_32 -o $outputPath
    if ($LASTEXITCODE -ne 0) {
        throw "C build failed: $($item.source)"
    }
}

$gooseOutputs = @(
    @{ source = 'benchmarks\parser\parser_bench.goose'; output = 'benchmarks\parser\parser_bench.exe' },
    @{ source = 'benchmarks\serializer\serializer_bench.goose'; output = 'benchmarks\serializer\serializer_bench.exe' },
    @{ source = 'benchmarks\router\router_bench.goose'; output = 'benchmarks\router\router_bench.exe' },
    @{ source = 'benchmarks\facade\facade_bench.goose'; output = 'benchmarks\facade\facade_bench.exe' },
    @{ source = 'benchmarks\server\bench_server.goose'; output = 'benchmarks\server\bench_server.exe' },
    @{ source = 'benchmarks\baseline\goose_server.goose'; output = 'benchmarks\baseline\goose_server.exe' },
    @{ source = 'experiments\event_loop\tests\event_loop_server.goose'; output = 'experiments\event_loop\tests\event_loop_server.exe' }
)
foreach ($item in $gooseOutputs) {
    $sourcePath = Join-Path $root $item.source
    $outputPath = Join-Path $root $item.output
    Write-Host "Building $($item.source)"
    & goose build $sourcePath --cc $cc -o $outputPath
    if ($LASTEXITCODE -ne 0) {
        throw "Goose build failed: $($item.source)"
    }
}

Write-Host 'All benchmark executables built.'
