param(
    [string]$RunId = '',
    [string]$ResultsDir = '',
    [int]$Repetitions = 0
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\common\BenchSupport.ps1')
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
if ($Repetitions -le 0) {
    $Repetitions = [int]$script:BenchConfig.microbenchmark_repetitions
}
$samples = [int]$script:BenchConfig.microbenchmark_latency_samples
$warmupOps = [int]$script:BenchConfig.warmup.microbenchmarks_ops

function ConvertFrom-BenchLine {
    param([string]$Line)
    $metrics = [ordered]@{}
    foreach ($match in [regex]::Matches($Line, '(\w+)=([^\s]+)')) {
        $key = $match.Groups[1].Value
        $value = $match.Groups[2].Value
        if ($key -eq 'name') {
            $metrics[$key] = $value
        } else {
            $number = 0.0
            if ([double]::TryParse($value, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) {
                $metrics[$key] = $number
            } else {
                $metrics[$key] = $value
            }
        }
    }
    return $metrics
}

function Get-MetricSummary {
    param([object[]]$Runs, [string]$Metric)
    $values = @($Runs | ForEach-Object { [double]$_.metrics[$Metric] })
    $stats = Get-BenchSummaryStats -Values $values
    $stats['values'] = $values
    if ($stats.median -ne 0.0) {
        $stats['spread_percent_of_median'] = [math]::Round((($stats.max - $stats.min) / $stats.median) * 100.0, 3)
    } else {
        $stats['spread_percent_of_median'] = 0.0
    }
    return $stats
}

function Invoke-MicroSuite {
    param(
        [string]$Suite,
        [string]$Executable,
        [string[]]$Cases,
        [int]$Ops
    )
    $caseResults = @()
    foreach ($caseName in $Cases) {
        $runs = @()
        for ($repetition = 1; $repetition -le $Repetitions; $repetition++) {
            $arguments = @($caseName, [string]$Ops, [string]$samples)
            $process = Start-BenchProcess -FilePath $Executable -Arguments $arguments
            $startedUtc = [DateTime]::UtcNow.ToString('o')
            $completed = Wait-BenchExit -Process $process -Label "microbenchmark $Suite/$caseName repetition $repetition" -TimeoutMs 600000
            $line = ($completed.StdOut -split "`r?`n" | Where-Object { $_ -match '^BENCH ' } | Select-Object -Last 1)
            if (-not $line) {
                throw "No BENCH line for $Suite/$caseName`: $($completed.StdOut) $($completed.StdErr)"
            }
            $parsed = ConvertFrom-BenchLine -Line $line
            if ($parsed['name'] -ne "$Suite/$caseName") {
                throw "Benchmark name mismatch for $Suite/$caseName`: got $($parsed['name'])"
            }
            $runs += [ordered]@{
                repetition = $repetition
                started_utc = $startedUtc
                finished_utc = [DateTime]::UtcNow.ToString('o')
                metrics = $parsed
                process_metrics = $completed.ProcessMetrics
            }
        }
        $summary = [ordered]@{}
        foreach ($metric in @(
            'ops_per_sec',
            'bytes_per_sec',
            'elapsed_ns',
            'latency_avg_ns',
            'p50_ns',
            'p95_ns',
            'p99_ns',
            'successful',
            'rejected',
            'handled',
            'other_outcomes'
        )) {
            if ($runs[0].metrics.Contains($metric)) {
                $summary[$metric] = Get-MetricSummary -Runs $runs -Metric $metric
            }
        }
        $memorySummary = [ordered]@{}
        foreach ($memoryMetric in @(
            'peak_working_set_bytes',
            'max_private_bytes',
            'peak_commit_bytes',
            'max_working_set_bytes',
            'max_commit_bytes'
        )) {
            $memoryValues = @($runs | ForEach-Object { [double]$_.process_metrics[$memoryMetric] })
            $memoryStats = Get-BenchSummaryStats -Values $memoryValues
            $memoryStats['values'] = $memoryValues
            if ($memoryStats.median -ne 0.0) {
                $memoryStats['spread_percent_of_median'] = [math]::Round((($memoryStats.max - $memoryStats.min) / $memoryStats.median) * 100.0, 3)
            } else {
                $memoryStats['spread_percent_of_median'] = 0.0
            }
            $memorySummary[$memoryMetric] = $memoryStats
        }
        $caseResults += [ordered]@{
            case = "$Suite/$caseName"
            command = @($Executable, $caseName, [string]$Ops, [string]$samples)
            metrics = $summary
            process_memory = $memorySummary
            runs = $runs
        }
    }
    $document = [ordered]@{
        schema_version = 1
        run_id = $RunId
        timestamp_utc = [DateTime]::UtcNow.ToString('o')
        metadata = $metadata
        parameters = [ordered]@{
            repetitions = $Repetitions
            operations_per_repetition = $Ops
            internal_warmup_operations = $warmupOps
            latency_samples_per_repetition = $samples
            timer = 'QueryPerformanceCounter via benchmarks/common/bench_native.c'
            timer_resolution_note = 'Per-operation latency samples include QPC call overhead and show approximately 100 ns granularity on this host; use throughput for primary ops/sec comparisons.'
        }
        cases = $caseResults
    }
    $outputPath = Join-Path $ResultsDir "$Suite.json"
    Save-BenchJson -Path $outputPath -Value $document
    return $caseResults
}

$parserCases = @(
    'minimal_get',
    'multiple_headers',
    'query_params',
    'path_params',
    'post_small_body',
    'post_medium_body',
    'post_near_max_body',
    'binary_body',
    'headers_and_query',
    'invalid_request',
    'incomplete_request',
    'conflicting_content_length',
    'unsupported_transfer_encoding',
    'max_target_body',
    'max_headers',
    'oversized_target'
)
$serializerCases = @(
    'response_minimal',
    'response_multiple_headers',
    'response_small_text',
    'response_medium',
    'response_large',
    'response_near_max',
    'response_binary',
    'response_head',
    'response_bodyless_204',
    'response_capacity_failure',
    'response_invalid_header',
    'response_status_201',
    'response_status_404',
    'request_minimal',
    'request_multiple_headers',
    'request_post_medium'
)
$routerCases = @(
    'root_static',
    'static_route_table',
    'param_route',
    'multi_param_route',
    'query_parse',
    'param_and_query',
    'not_found',
    'method_not_allowed',
    'automatic_options',
    'middleware_one',
    'middleware_three'
)
$facadeCases = @(
    'request_accessors',
    'request_query',
    'response_text',
    'response_json_small',
    'response_json_invalid',
    'response_build_commit'
)

$suites = @(
    [ordered]@{ suite = 'parser'; executable = (Join-Path $script:BenchRepoRoot 'benchmarks\parser\parser_bench.exe'); cases = $parserCases; ops = 100000 },
    [ordered]@{ suite = 'serializer'; executable = (Join-Path $script:BenchRepoRoot 'benchmarks\serializer\serializer_bench.exe'); cases = $serializerCases; ops = 50000 },
    [ordered]@{ suite = 'router'; executable = (Join-Path $script:BenchRepoRoot 'benchmarks\router\router_bench.exe'); cases = $routerCases; ops = 50000 },
    [ordered]@{ suite = 'facade'; executable = (Join-Path $script:BenchRepoRoot 'benchmarks\facade\facade_bench.exe'); cases = $facadeCases; ops = 50000 }
)

$csvRows = @()
foreach ($suite in $suites) {
    if (-not (Test-Path -LiteralPath $suite.executable)) {
        throw "Missing benchmark executable: $($suite.executable). Run benchmarks/scripts/build-all.ps1 first."
    }
    Write-Host "Running $($suite.suite) microbenchmarks ($Repetitions repetitions)..."
    $caseResults = Invoke-MicroSuite -Suite $suite.suite -Executable $suite.executable -Cases $suite.cases -Ops $suite.ops
    foreach ($caseResult in $caseResults) {
        foreach ($metricName in @('ops_per_sec', 'bytes_per_sec', 'latency_avg_ns', 'p50_ns', 'p95_ns', 'p99_ns')) {
            if ($caseResult.metrics.Contains($metricName)) {
                $m = $caseResult.metrics[$metricName]
                $csvRows += [pscustomobject]@{
                    suite = $suite.suite
                    case = $caseResult.case
                    metric = $metricName
                    median = $m.median
                    min = $m.min
                    max = $m.max
                    spread_percent_of_median = $m.spread_percent_of_median
                }
            }
        }
    }
}

$csvPath = Join-Path $ResultsDir 'microbenchmarks.csv'
$csvRows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8
Write-Host "Microbenchmarks complete: $ResultsDir"
