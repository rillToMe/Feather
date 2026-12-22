param(
    [string]$RunId = '',
    [string]$ResultsDir = '',
    [int]$Waves = 20,
    [int]$WaveRequests = 500,
    [int]$WaveConcurrency = 32
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\common\BenchServerRunner.ps1')

$context = Get-BenchRunContext -RunId $RunId -ResultsDir $ResultsDir
$productionExe = Join-Path $script:BenchRepoRoot 'benchmarks\server\bench_server.exe'
if (-not (Test-Path -LiteralPath $productionExe)) {
    throw "Missing benchmark executable: $productionExe. Run benchmarks/scripts/build-all.ps1 first."
}
$port = [int]$script:BenchConfig.ports.production_server
$outputPath = Join-Path $context.ResultsDir 'stress-scenarios.json'

function Invoke-RecoveryCheck {
    param([System.Diagnostics.Process]$ServerProcess, [string]$Label)
    $loadgenResult = Invoke-BenchLoadGen `
        -LoadGenArguments @('--port', [string]$port, '--path', '/plain', '--connections', '1', '--requests', '100', '--warmup-requests', '10', '--timeout-ms', '5000') `
        -ServerProcess $ServerProcess
    $recoveryFailures = [int64]$loadgenResult['http_errors'] + [int64]$loadgenResult['connection_failures'] + [int64]$loadgenResult['timeouts'] + [int64]$loadgenResult['protocol_failures']
    return [ordered]@{
        label = $Label
        success = ($recoveryFailures -eq 0 -and $loadgenResult['successful'] -eq 100)
        completed = $loadgenResult['completed']
        successful = $loadgenResult['successful']
        failure_count = $recoveryFailures
        latency_avg_ms = $loadgenResult['latency_avg_ms']
        client_exit_code = $loadgenResult['loadgen_exit_code']
    }
}

function Invoke-RawTcpProbe {
    param(
        [int]$Port,
        [string]$Payload,
        [int]$ReceiveTimeoutMs = 8000,
        [int]$AfterConnectDelayMs = 0,
        [switch]$CloseImmediately
    )
    $client = [System.Net.Sockets.TcpClient]::new()
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $responseText = ''
    $status = 0
    $eof = $false
    $timedOut = $false
    $errorText = ''
    try {
        $client.ReceiveTimeout = $ReceiveTimeoutMs
        $client.SendTimeout = 5000
        $client.Connect('127.0.0.1', $Port)
        if ($CloseImmediately) {
            $client.Close()
            $stopwatch.Stop()
            return [ordered]@{
                elapsed_ms = [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 3)
                status = 0
                response = ''
                eof = $true
                timed_out = $false
                error = ''
                closed_immediately = $true
            }
        }
        if ($AfterConnectDelayMs -gt 0) {
            Start-Sleep -Milliseconds $AfterConnectDelayMs
        }
        $stream = $client.GetStream()
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($Payload)
        if ($bytes.Length -gt 0) {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
        }
        $memory = [System.IO.MemoryStream]::new()
        $buffer = [byte[]]::new(4096)
        try {
            while ($true) {
                $read = $stream.Read($buffer, 0, $buffer.Length)
                if ($read -le 0) {
                    $eof = $true
                    break
                }
                $memory.Write($buffer, 0, $read)
            }
        } catch {
            $message = $_.Exception.Message
            if ($message -match 'timed out|Timeout') {
                $timedOut = $true
            } else {
                $errorText = $message
            }
        }
        if ($memory.Length -gt 0) {
            $responseText = [System.Text.Encoding]::ASCII.GetString($memory.ToArray())
        }
        $memory.Dispose()
        if ($responseText -match '^HTTP/1\.1\s+(\d{3})') {
            $status = [int]$Matches[1]
        }
    } catch {
        $errorText = $_.Exception.Message
    } finally {
        try { $client.Close() } catch { }
    }
    $stopwatch.Stop()
    return [ordered]@{
        elapsed_ms = [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 3)
        status = $status
        response = $responseText
        eof = $eof
        timed_out = $timedOut
        error = $errorText
        closed_immediately = $false
    }
}

$document = [ordered]@{
    schema_version = 1
    run_id = $context.RunId
    suite = 'stress-scenarios'
    timestamp_utc = [DateTime]::UtcNow.ToString('o')
    metadata = $context.Metadata
    parameters = [ordered]@{
        waves = $Waves
        wave_requests = $WaveRequests
        wave_concurrency = $WaveConcurrency
        slow_client_request_timeout_ms = 5000
        notes = 'Protocol probes intentionally exercise parser error paths, request deadlines, and abrupt disconnect recovery; recovery checks reuse the same server process.'
    }
    waves = $null
    protocol_probes = $null
}

$waveDocument = $null
$waveServer = Start-BenchProcess -FilePath $productionExe -Arguments @([string]$port)
try {
    $readyLine = Wait-BenchReady -Process $waveServer -Pattern 'BENCH_SERVER_READY' -TimeoutMs 10000
    $startSnapshot = Get-BenchServerSnapshotSummary -Process $waveServer
    $warmup = Invoke-BenchLoadGen `
        -LoadGenArguments @('--port', [string]$port, '--path', '/plain', '--connections', [string]$WaveConcurrency, '--requests', '200', '--warmup-requests', '100', '--timeout-ms', '5000') `
        -ServerProcess $waveServer
    $waveRuns = @()
    for ($wave = 1; $wave -le $Waves; $wave++) {
        $waveResult = Invoke-BenchLoadGen `
            -LoadGenArguments @('--port', [string]$port, '--path', '/plain', '--connections', [string]$WaveConcurrency, '--requests', [string]$WaveRequests, '--warmup-requests', '0', '--timeout-ms', '5000') `
            -ServerProcess $waveServer
        $waveRuns += [ordered]@{
            wave = $wave
            attempted = $waveResult['attempted']
            completed = $waveResult['completed']
            successful = $waveResult['successful']
            failure_count = ($waveResult['http_errors'] + $waveResult['connection_failures'] + $waveResult['timeouts'] + $waveResult['protocol_failures'])
            elapsed_ms = $waveResult['elapsed_ms']
            completed_rps = $waveResult['completed_rps']
            p50_ms = $waveResult['p50_ms']
            p95_ms = $waveResult['p95_ms']
            p99_ms = $waveResult['p99_ms']
            max_active_connections = $waveResult['max_active_connections']
            client_exit_code = $waveResult['loadgen_exit_code']
        }
    }
    $endSnapshot = Get-BenchServerSnapshotSummary -Process $waveServer
    $serverAlive = -not $waveServer.HasExited
    $waveFailures = 0
    foreach ($waveRun in $waveRuns) { $waveFailures += $waveRun.failure_count }
    $waveDocument = [ordered]@{
        name = 'connection-waves'
        ready_line = $readyLine
        server_arguments = @([string]$port)
        server_alive_after = $serverAlive
        server_start_snapshot = $startSnapshot
        server_end_snapshot = $endSnapshot
        warmup = [ordered]@{
            attempted = $warmup['attempted']
            successful = $warmup['successful']
            failure_count = ($warmup['http_errors'] + $warmup['connection_failures'] + $warmup['timeouts'] + $warmup['protocol_failures'])
        }
        wave_count = $Waves
        total_measured_requests = $Waves * $WaveRequests
        total_failures = $waveFailures
        passed = ($serverAlive -and $waveFailures -eq 0)
        waves = $waveRuns
    }
} finally {
    Stop-BenchProcess $waveServer
}
$document['waves'] = $waveDocument
Save-BenchJson -Path $outputPath -Value $document
Write-Host 'Connection-wave stress complete.'

$protocolResults = @()
$probeServer = Start-BenchProcess -FilePath $productionExe -Arguments @([string]$port)
try {
    $probeReady = Wait-BenchReady -Process $probeServer -Pattern 'BENCH_SERVER_READY' -TimeoutMs 10000
    $baselineRecovery = Invoke-RecoveryCheck -ServerProcess $probeServer -Label 'baseline-before-probes'
    $probeCases = @(
        @{
            name = 'malformed_header'
            request = "GET /plain HTTP/1.1`r`nHost: localhost`r`nBad Header: value`r`n`r`n"
            expected_status = 400
            kind = 'raw'
        },
        @{
            name = 'malformed_request_line'
            request = "BADREQUEST`r`n`r`n"
            expected_status = 400
            kind = 'raw'
        },
        @{
            name = 'oversized_target'
            request = "GET /" + ('a' * 2048) + " HTTP/1.1`r`nHost: localhost`r`n`r`n"
            expected_status = 414
            kind = 'raw'
        },
        @{
            name = 'unsupported_transfer_encoding'
            request = "POST /echo HTTP/1.1`r`nHost: localhost`r`nTransfer-Encoding: chunked`r`n`r`n0`r`n`r`n"
            expected_status = 501
            kind = 'raw'
        }
    )
    foreach ($case in $probeCases) {
        $probe = Invoke-RawTcpProbe -Port $port -Payload $case.request
        $recovery = Invoke-RecoveryCheck -ServerProcess $probeServer -Label "recovery-after-$($case.name)"
        $passed = ($probe.status -eq $case.expected_status -and $recovery.success -and -not $probeServer.HasExited)
        $protocolResults += [ordered]@{
            name = $case.name
            kind = 'malformed-or-unsupported-request'
            expected_status = $case.expected_status
            passed = $passed
            probe = $probe
            recovery = $recovery
            server_alive = (-not $probeServer.HasExited)
        }
        Save-BenchJson -Path $outputPath -Value $document
    }

    $oversizedLoadgen = Invoke-BenchLoadGen `
        -LoadGenArguments @('--port', [string]$port, '--path', '/echo', '--method', 'POST', '--body-bytes', '8193', '--connections', '1', '--requests', '10', '--warmup-requests', '0', '--expected-status', '413', '--timeout-ms', '5000') `
        -ServerProcess $probeServer
    $oversizedFailures = $oversizedLoadgen['http_errors'] + $oversizedLoadgen['connection_failures'] + $oversizedLoadgen['timeouts'] + $oversizedLoadgen['protocol_failures']
    $oversizedRecovery = Invoke-RecoveryCheck -ServerProcess $probeServer -Label 'recovery-after-oversized-body'
    $protocolResults += [ordered]@{
        name = 'oversized_body_8193'
        kind = 'loadgen-expected-413'
        expected_status = 413
        passed = ($oversizedFailures -eq 0 -and $oversizedLoadgen['successful'] -eq 10 -and $oversizedRecovery.success)
        metrics = [ordered]@{
            attempted = $oversizedLoadgen['attempted']
            completed = $oversizedLoadgen['completed']
            successful = $oversizedLoadgen['successful']
            failure_count = $oversizedFailures
            loadgen_exit_code = $oversizedLoadgen['loadgen_exit_code']
            elapsed_ms = $oversizedLoadgen['elapsed_ms']
        }
        recovery = $oversizedRecovery
        server_alive = (-not $probeServer.HasExited)
    }
    Save-BenchJson -Path $outputPath -Value $document

    $slowProbe = Invoke-RawTcpProbe -Port $port -Payload "GET /plain HTTP/1.1`r`nHost: localhost`r`n" -ReceiveTimeoutMs 12000
    $slowRecovery = Invoke-RecoveryCheck -ServerProcess $probeServer -Label 'recovery-after-slow-partial-client'
    $slowPassed = ($slowProbe.elapsed_ms -ge 4500 -and $slowProbe.response -eq '' -and $slowRecovery.success -and -not $probeServer.HasExited)
    $protocolResults += [ordered]@{
        name = 'slow_partial_request'
        kind = 'request-deadline'
        expected_behavior = 'server closes after approximately 5000 ms request timeout and accepts subsequent requests'
        passed = $slowPassed
        probe = $slowProbe
        recovery = $slowRecovery
        server_alive = (-not $probeServer.HasExited)
    }
    Save-BenchJson -Path $outputPath -Value $document

    $abruptProbe = Invoke-RawTcpProbe -Port $port -Payload '' -CloseImmediately
    $abruptRecovery = Invoke-RecoveryCheck -ServerProcess $probeServer -Label 'recovery-after-abrupt-disconnect'
    $protocolResults += [ordered]@{
        name = 'abrupt_disconnect'
        kind = 'connect-close-without-request'
        passed = ($abruptRecovery.success -and -not $probeServer.HasExited)
        probe = $abruptProbe
        recovery = $abruptRecovery
        server_alive = (-not $probeServer.HasExited)
    }
    Save-BenchJson -Path $outputPath -Value $document
} finally {
    Stop-BenchProcess $probeServer
}

$document['protocol_probes'] = [ordered]@{
    ready_line = $probeReady
    baseline_recovery = $baselineRecovery
    scenarios = $protocolResults
    passed = ($baselineRecovery.success -and (@($protocolResults | Where-Object { -not $_.passed }).Count -eq 0))
}
Save-BenchJson -Path $outputPath -Value $document
Write-Host "Stress scenarios complete: $outputPath"
