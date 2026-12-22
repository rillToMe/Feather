$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'event_loop_milestone10_helpers.ps1')

$server = $null
$backgroundClients = @()
try {
    $server = Start-EventServer -Port 18110 -ServerArgs @(
        '--capacity', '8',
        '--request-timeout', '2000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-requests', '2',
        '--max-runtime', '15000'
    )
    $slow = Start-EventClient @('slow-read', '18110', '/big', '512', '512', '15', '5000', '0', '0')
    $backgroundClients += $slow
    [void](Wait-EventClientLine $slow '^SLOW_READ_READY$' 5000)
    $slowOutput = Wait-EventClientExit $slow 'healthy slow reader' 5000
    if ($slowOutput -notmatch 'status=200 .*response_len=8086 .*complete=1 body_all_b=1 content_length=8000') {
        throw "Healthy slow reader did not receive full response: $slowOutput"
    }
    $fastOutput = Invoke-EventClient @('request', '18110', '/fast')
    if ($fastOutput -notmatch 'status=200') {
        throw "Slot reuse after slow reader failed: $fastOutput"
    }
    $summary = Wait-EventServerSummary $server 'healthy slow reader server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '2'
    Assert-SummaryField $summary 'closed_connections' '2'
    Assert-SummaryField $summary 'completed_requests' '2'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 1
    Assert-SummaryAtLeast $summary 'send_blocked_events' 1
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'request_deadline_closes', 'response_deadline_closes',
        'receive_errors', 'send_errors', 'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output "BACKPRESSURE_HEALTHY_SLOW_READER $($summary['line'])"
    Write-Output "BACKPRESSURE_HEALTHY_CLIENT $slowOutput"
    Stop-EventProcess $server
    $server = $null

    $server = Start-EventServer -Port 18111 -ServerArgs @(
        '--capacity', '1',
        '--request-timeout', '1000',
        '--response-timeout', '250',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-requests', '1',
        '--max-runtime', '6000'
    )
    $slow = Start-EventClient @('slow-read', '18111', '/big', '512', '256', '80', '3500', '0', '1')
    $backgroundClients += $slow
    [void](Wait-EventClientLine $slow '^SLOW_READ_READY$' 5000)
    Start-Sleep -Milliseconds 600
    $fastDuringPartial = Invoke-EventClient @('request', '18111', '/fast')
    if ($fastDuringPartial -notmatch 'status=200') {
        throw "Slot was not released at response deadline: $fastDuringPartial"
    }
    $fastDuringPartialMs = Get-Metric $fastDuringPartial 'elapsed_ms'
    if ($fastDuringPartialMs -gt 500) {
        throw "Fast request after response deadline was delayed: $fastDuringPartial"
    }
    $slowOutput = Wait-EventClientExit $slow 'deadline slow reader' 5000
    if ($slowOutput -notmatch 'complete=0') {
        throw "Response deadline did not stop slow response: $slowOutput"
    }
    $partialLen = Get-Metric $slowOutput 'response_len'
    if ($partialLen -le 0 -or $partialLen -ge 8086) {
        throw "Deadline slow reader received unexpected partial length: $slowOutput"
    }
    $summary = Wait-EventServerSummary $server 'response deadline server' 6000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '2'
    Assert-SummaryField $summary 'closed_connections' '2'
    Assert-SummaryField $summary 'completed_requests' '1'
    Assert-SummaryField $summary 'response_deadline_closes' '1'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 1
    Assert-SummaryAtLeast $summary 'send_blocked_events' 1
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'request_deadline_closes', 'receive_errors', 'send_errors',
        'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output "BACKPRESSURE_RESPONSE_DEADLINE $($summary['line'])"
    Write-Output "BACKPRESSURE_RESPONSE_DEADLINE_CLIENT $slowOutput"
    Write-Output "BACKPRESSURE_RESPONSE_DEADLINE_RECOVERY_MS=$fastDuringPartialMs"
    Stop-EventProcess $server
    $server = $null

    $server = Start-EventServer -Port 18112 -ServerArgs @(
        '--capacity', '4',
        '--request-timeout', '1000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-runtime', '1200'
    )
    $disconnectOutput = Invoke-EventClient @('disconnect-response', '18112', '100')
    if ($disconnectOutput -notmatch 'DISCONNECT_RESPONSE_CLOSED after_read=64 hold_ms=100') {
        throw "Partial response disconnect client output mismatch: $disconnectOutput"
    }
    $summary = Wait-EventServerSummary $server 'partial response disconnect server' 5000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '1'
    Assert-SummaryField $summary 'closed_connections' '1'
    Assert-SummaryField $summary 'completed_requests' '0'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 1
    Assert-SummaryAtLeast $summary 'send_blocked_events' 1
    Assert-SummaryAtLeast $summary 'send_errors' 1
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'request_deadline_closes', 'response_deadline_closes',
        'receive_errors', 'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output "BACKPRESSURE_PARTIAL_DISCONNECT $($summary['line'])"
    Write-Output "BACKPRESSURE_PARTIAL_DISCONNECT_CLIENT $disconnectOutput"
    Stop-EventProcess $server
    $server = $null

    Write-Output 'All event loop backpressure checks passed'
} finally {
    foreach ($client in $backgroundClients) {
        Stop-EventProcess $client
    }
    Stop-EventProcess $server
}
