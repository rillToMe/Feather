$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'event_loop_milestone10_helpers.ps1')

$script:SoakServer = $null
$script:SoakSamples = @()

function Sample-SoakServer {
    param([string]$Phase)
    $script:SoakServer.Refresh()
    $sample = [pscustomobject]@{
        Phase = $Phase
        WorkingSetMB = [math]::Round($script:SoakServer.WorkingSet64 / 1MB, 3)
        PrivateMB = [math]::Round($script:SoakServer.PrivateMemorySize64 / 1MB, 3)
        PeakWorkingSetMB = [math]::Round($script:SoakServer.PeakWorkingSet64 / 1MB, 3)
    }
    $script:SoakSamples += $sample
    return $sample
}

function Invoke-SampledClient {
    param(
        [string[]]$ClientArgs,
        [string]$Phase,
        [int]$TimeoutMs = 30000,
        [int]$SampleIntervalMs = 200
    )
    $process = Start-EventClient $ClientArgs
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $process.HasExited) {
        if ($stopwatch.ElapsedMilliseconds -gt $TimeoutMs) {
            Stop-EventProcess $process
            throw "Sampled client timed out in phase $Phase`: $($ClientArgs -join ' ')"
        }
        if ($process.WaitForExit($SampleIntervalMs)) {
            break
        }
        [void](Sample-SoakServer $Phase)
    }
    $stdout = $process.StandardOutput.ReadToEnd()
    $stderr = $process.StandardError.ReadToEnd()
    $exitCode = $process.ExitCode
    $process.Dispose()
    $combined = ($stdout + "`n" + $stderr).Trim()
    if ($exitCode -ne 0) {
        throw "Sampled client failed in phase $Phase exit=$exitCode`: $combined"
    }
    return $combined
}

$server = $null
$backgroundClients = @()
try {
    $server = Start-EventServer -Port 18130 -ServerArgs @(
        '--capacity', '16',
        '--request-timeout', '400',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-requests', '311',
        '--max-runtime', '30000'
    )
    $script:SoakServer = $server
    $initialSample = Sample-SoakServer 'initial_ready'
    Write-Output ("SOAK_INITIAL ws_mb={0:F3} private_mb={1:F3} peak_ws_mb={2:F3}" -f `
        $initialSample.WorkingSetMB, $initialSample.PrivateMB, $initialSample.PeakWorkingSetMB)

    for ($wave = 1; $wave -le 5; $wave++) {
        $output = Invoke-SampledClient @('cycles', '18130', '40', '/fast', '5000') "cycles_wave_$wave" 20000
        if ($output -notmatch 'completed=40 failed=0') {
            throw "Soak cycle wave $wave failed: $output"
        }
        Write-Output "SOAK_CYCLES_WAVE=$wave $output"
    }

    $malformedOutput = Invoke-SampledClient @('malformed', '18130', '40') 'malformed_batch' 30000
    if ($malformedOutput -notmatch 'count=40 completed=40 failed=0 status=400') {
        throw "Soak malformed batch failed: $malformedOutput"
    }
    Write-Output "SOAK_MALFORMED $malformedOutput"

    $failureOutput = Invoke-SampledClient @('cycles', '18130', '30', '/fail', '5000', '500') 'handler_failures' 30000
    if ($failureOutput -notmatch 'completed=30 failed=0 expected_status=500') {
        throw "Soak handler failure batch failed: $failureOutput"
    }
    Write-Output "SOAK_HANDLER_FAILURES $failureOutput"

    $slowClients = @()
    for ($index = 0; $index -lt 16; $index++) {
        $client = Start-EventClient @('slow-read', '18130', '/big', '512', '512', '5', '6000', '2500', '0')
        $backgroundClients += $client
        $slowClients += $client
    }
    foreach ($client in $slowClients) {
        [void](Wait-EventClientLine $client '^SLOW_READ_READY$' 6000)
    }
    [void](Sample-SoakServer 'saturation_slow_ready')

    $overflowClients = @()
    for ($index = 0; $index -lt 4; $index++) {
        $overflow = Start-EventClient @('hold-until-close', '18130', '3000', '1')
        $backgroundClients += $overflow
        $overflowClients += $overflow
    }
    for ($index = 0; $index -lt $overflowClients.Count; $index++) {
        $overflowOutput = Wait-EventClientExit $overflowClients[$index] "soak overflow client $index" 5000
        if ($overflowOutput -notmatch 'read_ok=1 response_len=0') {
            throw "Soak overflow client $index mismatch: $overflowOutput"
        }
    }
    for ($index = 0; $index -lt $slowClients.Count; $index++) {
        $slowOutput = Wait-EventClientExit $slowClients[$index] "soak slow client $index" 7000
        if ($slowOutput -notmatch 'status=200 .*response_len=8086 .*complete=1 body_all_b=1') {
            throw "Soak slow client $index failed: $slowOutput"
        }
    }
    [void](Sample-SoakServer 'saturation_recovered')

    $recoveryOutput = Invoke-SampledClient @('multi', '18130', '16', '/fast', '5000') 'recovery_multi' 10000
    if ($recoveryOutput -notmatch 'completed=16 failed=0') {
        throw "Soak recovery multi failed: $recoveryOutput"
    }
    Write-Output "SOAK_RECOVERY $recoveryOutput"

    $holdClients = @()
    for ($index = 0; $index -lt 4; $index++) {
        $hold = Start-EventClient @('hold-until-close', '18130', '3000', '1')
        $backgroundClients += $hold
        $holdClients += $hold
    }
    foreach ($hold in $holdClients) {
        [void](Wait-EventClientLine $hold '^HOLD_ACTIVE$' 3000)
    }
    $idleFastOutput = Invoke-SampledClient @('multi', '18130', '8', '/fast', '5000') 'idle_phase_fast' 10000
    if ($idleFastOutput -notmatch 'completed=8 failed=0') {
        throw "Soak fast requests during idle timeouts failed: $idleFastOutput"
    }
    Write-Output "SOAK_IDLE_FAST $idleFastOutput"
    for ($index = 0; $index -lt $holdClients.Count; $index++) {
        $holdOutput = Wait-EventClientExit $holdClients[$index] "soak idle hold client $index" 5000
        if ($holdOutput -notmatch 'read_ok=1 response_len=0') {
            throw "Soak idle hold client $index mismatch: $holdOutput"
        }
    }

    $afterSample = Sample-SoakServer 'after_workload'
    Start-Sleep -Milliseconds 300
    $idleSample = Sample-SoakServer 'after_idle_300ms'

    $finalOutput = Invoke-EventClient @('request', '18130', '/fast')
    if ($finalOutput -notmatch 'status=200') {
        throw "Soak final request failed: $finalOutput"
    }

    $summary = Wait-EventServerSummary $server 'soak server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '319'
    Assert-SummaryField $summary 'rejected_connections' '4'
    Assert-SummaryField $summary 'closed_connections' '319'
    Assert-SummaryField $summary 'completed_requests' '311'
    Assert-SummaryField $summary 'parse_error_responses' '40'
    Assert-SummaryField $summary 'handler_failures' '30'
    Assert-SummaryField $summary 'request_deadline_closes' '4'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 16
    Assert-SummaryAtLeast $summary 'send_blocked_events' 16
    Assert-SummaryZero $summary @('serialization_failures', 'response_deadline_closes', 'receive_errors',
        'send_errors', 'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    foreach ($sample in $script:SoakSamples) {
        Write-Output ("SOAK_MEM phase={0} ws_mb={1:F3} private_mb={2:F3} peak_ws_mb={3:F3}" -f `
            $sample.Phase, $sample.WorkingSetMB, $sample.PrivateMB, $sample.PeakWorkingSetMB)
    }
    $privateDelta = [math]::Round($afterSample.PrivateMB - $initialSample.PrivateMB, 3)
    $workingSetDelta = [math]::Round($afterSample.WorkingSetMB - $initialSample.WorkingSetMB, 3)
    $idleDelta = [math]::Round([math]::Abs($idleSample.PrivateMB - $afterSample.PrivateMB), 3)
    $activeConnections = [int]$summary['accepted_connections'] - [int]$summary['closed_connections']
    if ($activeConnections -ne 0) {
        throw "Active connection accounting mismatch: $activeConnections"
    }
    Write-Output ("SOAK_MEMORY_SUMMARY initial_ws_mb={0:F3} after_ws_mb={1:F3} ws_delta_mb={2:F3} initial_private_mb={3:F3} after_private_mb={4:F3} private_delta_mb={5:F3} idle_private_delta_mb={6:F3} peak_ws_mb={7:F3} active_connections={8}" -f `
        $initialSample.WorkingSetMB, $afterSample.WorkingSetMB, $workingSetDelta, `
        $initialSample.PrivateMB, $afterSample.PrivateMB, $privateDelta, $idleDelta, $idleSample.PeakWorkingSetMB, $activeConnections)
    Write-Output "SOAK_SUMMARY $($summary['line'])"
    if ($privateDelta -gt 8.0) {
        throw "Private memory grew beyond 8 MB during soak: $privateDelta MB"
    }
    if ($workingSetDelta -gt 8.0) {
        throw "Working set grew beyond 8 MB during soak: $workingSetDelta MB"
    }
    if ($idleDelta -gt 2.0) {
        throw "Private memory changed after idle settle: $idleDelta MB"
    }
    Stop-EventProcess $server
    $server = $null
    $script:SoakServer = $null
    Write-Output 'All event loop soak checks passed'
} finally {
    foreach ($client in $backgroundClients) {
        Stop-EventProcess $client
    }
    Stop-EventProcess $server
}
