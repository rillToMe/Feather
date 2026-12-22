$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'event_loop_milestone10_helpers.ps1')

$script:LongSoakServer = $null
$script:LongSoakSamples = @()

function Sample-LongSoak {
    param([string]$Phase)
    $script:LongSoakServer.Refresh()
    $sample = [pscustomobject]@{
        Phase = $Phase
        WorkingSetMB = [math]::Round($script:LongSoakServer.WorkingSet64 / 1MB, 3)
        PrivateMB = [math]::Round($script:LongSoakServer.PrivateMemorySize64 / 1MB, 3)
        PeakWorkingSetMB = [math]::Round($script:LongSoakServer.PeakWorkingSet64 / 1MB, 3)
    }
    $script:LongSoakSamples += $sample
    return $sample
}

function Wait-SampledClientExit {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Label,
        [string]$Phase,
        [int]$TimeoutMs = 10000
    )
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $Process.HasExited) {
        if ($stopwatch.ElapsedMilliseconds -gt $TimeoutMs) {
            Stop-EventProcess $Process
            throw "$Label timed out after $TimeoutMs ms"
        }
        if ($Process.WaitForExit(500)) {
            break
        }
        [void](Sample-LongSoak $Phase)
    }
    $stdout = $Process.StandardOutput.ReadToEnd()
    $stderr = $Process.StandardError.ReadToEnd()
    $exitCode = $Process.ExitCode
    $Process.Dispose()
    $combined = ($stdout + "`n" + $stderr).Trim()
    if ($exitCode -ne 0) {
        throw "$Label failed with exit=$exitCode`: $combined"
    }
    return $combined
}

$waves = 6
$completedPerWave = 78
$server = $null
$backgroundClients = @()
try {
    $server = Start-EventServer -Port 18180 -ServerArgs @(
        '--capacity', '4',
        '--request-timeout', '300',
        '--response-timeout', '1000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-requests', [string]($waves * $completedPerWave + 1),
        '--max-runtime', '120000'
    )
    $script:LongSoakServer = $server
    $initialSample = Sample-LongSoak 'initial_ready'
    $soakTimer = [System.Diagnostics.Stopwatch]::StartNew()
    Write-Output 'LONG_SOAK_CONFIG waves=6 capacity=4 request_timeout_ms=300 response_timeout_ms=1000 poll_ms=5 test_send_buffer_bytes=512'

    for ($wave = 1; $wave -le $waves; $wave++) {
        $cyclesOutput = Invoke-EventClient @('cycles', '18180', '50', '/fast', '5000') 20000
        if ($cyclesOutput -notmatch 'completed=50 failed=0') {
            throw "Long soak wave $wave cycles failed: $cyclesOutput"
        }
        $malformedOutput = Invoke-EventClient @('malformed', '18180', '10') 15000
        if ($malformedOutput -notmatch 'count=10 completed=10 failed=0 status=400') {
            throw "Long soak wave $wave malformed failed: $malformedOutput"
        }
        $failureOutput = Invoke-EventClient @('cycles', '18180', '10', '/fail', '5000', '500') 15000
        if ($failureOutput -notmatch 'completed=10 failed=0 expected_status=500') {
            throw "Long soak wave $wave handler failures failed: $failureOutput"
        }
        $healthySlowOutput = Invoke-EventClient @('slow-read', '18180', '/big', '512', '512', '5', '5000', '50', '0') 5000
        if ($healthySlowOutput -notmatch 'response_len=8086 .*complete=1 body_all_b=1') {
            throw "Long soak wave $wave healthy slow reader failed: $healthySlowOutput"
        }
        $disconnectOutput = Invoke-EventClient @('disconnect-response', '18180', '50') 5000
        if ($disconnectOutput -notmatch 'DISCONNECT_RESPONSE_CLOSED after_read=64 hold_ms=50') {
            throw "Long soak wave $wave partial disconnect failed: $disconnectOutput"
        }

        $holdClients = @()
        for ($index = 0; $index -lt 2; $index++) {
            $hold = Start-EventClient @('hold-until-close', '18180', '3000', '1')
            $backgroundClients += $hold
            $holdClients += $hold
        }
        foreach ($hold in $holdClients) {
            [void](Wait-EventClientLine $hold '^HOLD_ACTIVE$' 3000)
        }
        $idleFastOutput = Invoke-EventClient @('multi', '18180', '2', '/fast', '5000')
        if ($idleFastOutput -notmatch 'completed=2 failed=0') {
            throw "Long soak wave $wave idle-timeout fast clients failed: $idleFastOutput"
        }
        for ($index = 0; $index -lt $holdClients.Count; $index++) {
            $holdOutput = Wait-EventClientExit $holdClients[$index] "long soak wave $wave partial hold $index" 5000
            if ($holdOutput -notmatch 'read_ok=1 response_len=0') {
                throw "Long soak wave $wave partial hold $index mismatch: $holdOutput"
            }
        }

        $capacityReaders = @()
        for ($index = 0; $index -lt 4; $index++) {
            $reader = Start-EventClient @('slow-read', '18180', '/big', '512', '512', '5', '5000', '500', '0')
            $backgroundClients += $reader
            $capacityReaders += $reader
        }
        foreach ($reader in $capacityReaders) {
            [void](Wait-EventClientLine $reader '^SLOW_READ_READY$' 5000)
        }
        $overflowOutput = Invoke-EventClient @('hold-until-close', '18180', '3000', '1')
        if ($overflowOutput -notmatch 'read_ok=1 response_len=0') {
            throw "Long soak wave $wave overflow mismatch: $overflowOutput"
        }
        for ($index = 0; $index -lt $capacityReaders.Count; $index++) {
            $readerOutput = Wait-EventClientExit $capacityReaders[$index] "long soak wave $wave capacity slow $index" 6000
            if ($readerOutput -notmatch 'response_len=8086 .*complete=1 body_all_b=1') {
                throw "Long soak wave $wave capacity slow $index failed: $readerOutput"
            }
        }

        $deadlineClient = Start-EventClient @('slow-read', '18180', '/big', '512', '256', '80', '6000', '0', '1')
        $backgroundClients += $deadlineClient
        [void](Wait-EventClientLine $deadlineClient '^SLOW_READ_READY$' 5000)
        $deadlineOutput = Wait-SampledClientExit $deadlineClient "long soak wave $wave response deadline" "deadline_wave_$wave" 8000
        if ($deadlineOutput -notmatch 'complete=0') {
            throw "Long soak wave $wave response deadline unexpectedly completed: $deadlineOutput"
        }
        $deadlineLen = Get-Metric $deadlineOutput 'response_len'
        if ($deadlineLen -le 0 -or $deadlineLen -ge 8086) {
            throw "Long soak wave $wave response deadline length mismatch: $deadlineOutput"
        }
        $recoveryOutput = Invoke-EventClient @('request', '18180', '/fast')
        if ($recoveryOutput -notmatch 'status=200') {
            throw "Long soak wave $wave recovery failed: $recoveryOutput"
        }

        [void](Sample-LongSoak "wave_$wave")
        Write-Output ("LONG_SOAK_WAVE={0} cycles={1} malformed={2} failures={3} healthy_slow={4} disconnect={5} idle_fast={6} overflow={7} deadline={8} recovery={9}" -f `
            $wave, $cyclesOutput, $malformedOutput, $failureOutput, $healthySlowOutput, $disconnectOutput, `
            $idleFastOutput, $overflowOutput, $deadlineOutput, $recoveryOutput)
    }

    $soakTimer.Stop()
    $afterWorkloadSample = Sample-LongSoak 'after_workload'
    Start-Sleep -Milliseconds 300
    $idleSample = Sample-LongSoak 'after_idle_300ms'
    $finalOutput = Invoke-EventClient @('request', '18180', '/fast')
    if ($finalOutput -notmatch 'status=200') {
        throw "Long soak final request failed: $finalOutput"
    }
    $summary = Wait-EventServerSummary $server 'long soak server' 15000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '499'
    Assert-SummaryField $summary 'rejected_connections' '6'
    Assert-SummaryField $summary 'closed_connections' '499'
    Assert-SummaryField $summary 'completed_requests' '469'
    Assert-SummaryField $summary 'parse_error_responses' '60'
    Assert-SummaryField $summary 'handler_failures' '60'
    Assert-SummaryField $summary 'request_deadline_closes' '12'
    Assert-SummaryField $summary 'response_deadline_closes' '6'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 6
    Assert-SummaryAtLeast $summary 'send_blocked_events' 6
    Assert-SummaryAtLeast $summary 'send_errors' 6
    Assert-SummaryZero $summary @('serialization_failures', 'receive_errors', 'peer_disconnects',
        'accept_errors', 'poll_errors', 'close_errors')
    $activeConnections = [int]$summary['accepted_connections'] - [int]$summary['closed_connections']
    if ($activeConnections -ne 0) {
        throw "Long soak active connection accounting mismatch: $activeConnections"
    }
    foreach ($sample in $script:LongSoakSamples) {
        Write-Output ("LONG_SOAK_MEM phase={0} ws_mb={1:F3} private_mb={2:F3} peak_ws_mb={3:F3}" -f `
            $sample.Phase, $sample.WorkingSetMB, $sample.PrivateMB, $sample.PeakWorkingSetMB)
    }
    $wsDelta = [math]::Round($afterWorkloadSample.WorkingSetMB - $initialSample.WorkingSetMB, 3)
    $privateDelta = [math]::Round($afterWorkloadSample.PrivateMB - $initialSample.PrivateMB, 3)
    $idleDelta = [math]::Round([math]::Abs($idleSample.PrivateMB - $afterWorkloadSample.PrivateMB), 3)
    Write-Output ("LONG_SOAK_DURATION_MS={0:F3}" -f $soakTimer.Elapsed.TotalMilliseconds)
    Write-Output ("LONG_SOAK_MEMORY_SUMMARY initial_ws_mb={0:F3} after_ws_mb={1:F3} ws_delta_mb={2:F3} initial_private_mb={3:F3} after_private_mb={4:F3} private_delta_mb={5:F3} idle_private_delta_mb={6:F3} peak_ws_mb={7:F3} active_connections={8}" -f `
        $initialSample.WorkingSetMB, $afterWorkloadSample.WorkingSetMB, $wsDelta, `
        $initialSample.PrivateMB, $afterWorkloadSample.PrivateMB, $privateDelta, $idleDelta, `
        $idleSample.PeakWorkingSetMB, $activeConnections)
    Write-Output "LONG_SOAK_SUMMARY $($summary['line'])"
    if ($wsDelta -gt 8.0) {
        throw "Long soak working set grew beyond 8 MB: $wsDelta MB"
    }
    if ($privateDelta -gt 8.0) {
        throw "Long soak private commit grew beyond 8 MB: $privateDelta MB"
    }
    if ($idleDelta -gt 2.0) {
        throw "Long soak private commit changed after idle settle: $idleDelta MB"
    }
    Stop-EventProcess $server
    $server = $null
    $script:LongSoakServer = $null
    Write-Output 'All event loop long soak checks passed'
} finally {
    foreach ($client in $backgroundClients) {
        Stop-EventProcess $client
    }
    Stop-EventProcess $server
}
