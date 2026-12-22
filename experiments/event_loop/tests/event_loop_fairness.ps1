$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'event_loop_milestone10_helpers.ps1')

$server = $null
$backgroundClients = @()
try {
    $server = Start-EventServer -Port 18120 -ServerArgs @(
        '--capacity', '24',
        '--request-timeout', '2000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-requests', '49',
        '--max-runtime', '20000'
    )
    $slow = Start-EventClient @('slow-read', '18120', '/big', '512', '256', '20', '5000', '800', '0')
    $backgroundClients += $slow
    [void](Wait-EventClientLine $slow '^SLOW_READ_READY$' 5000)
    for ($trial = 1; $trial -le 3; $trial++) {
        $multiOutput = Invoke-EventClient @('multi', '18120', '16', '/fast', '5000')
        if ($multiOutput -notmatch 'completed=16 failed=0') {
            throw "Fast multi trial $trial failed during slow reader: $multiOutput"
        }
        $maxMs = Get-Metric $multiOutput 'max_ms'
        if ($maxMs -gt 250) {
            throw "Slow reader starved fast clients in trial ${trial}: $multiOutput"
        }
        Write-Output "FAIRNESS_ONE_SLOW_TRIAL=$trial $multiOutput"
    }
    $slowOutput = Wait-EventClientExit $slow 'fairness slow reader' 5000
    if ($slowOutput -notmatch 'status=200 .*response_len=8086 .*complete=1 body_all_b=1') {
        throw "Slow reader did not complete under fast load: $slowOutput"
    }
    $summary = Wait-EventServerSummary $server 'one slow reader fairness server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '49'
    Assert-SummaryField $summary 'closed_connections' '49'
    Assert-SummaryField $summary 'completed_requests' '49'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 1
    Assert-SummaryAtLeast $summary 'send_blocked_events' 1
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'request_deadline_closes', 'response_deadline_closes',
        'receive_errors', 'send_errors', 'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output "FAIRNESS_ONE_SLOW_SUMMARY $($summary['line'])"
    Write-Output "FAIRNESS_ONE_SLOW_CLIENT $slowOutput"
    Stop-EventProcess $server
    $server = $null

    $server = Start-EventServer -Port 18121 -ServerArgs @(
        '--capacity', '32',
        '--request-timeout', '2000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-requests', '16',
        '--max-runtime', '20000'
    )
    $slowClients = @()
    for ($index = 0; $index -lt 4; $index++) {
        $client = Start-EventClient @('slow-read', '18121', '/big', '512', '512', '20', '5000', '800', '0')
        $backgroundClients += $client
        $slowClients += $client
    }
    foreach ($client in $slowClients) {
        [void](Wait-EventClientLine $client '^SLOW_READ_READY$' 5000)
    }
    $multiOutput = Invoke-EventClient @('multi', '18121', '12', '/fast', '5000')
    if ($multiOutput -notmatch 'completed=12 failed=0') {
        throw "Fast multi failed during multiple partial responses: $multiOutput"
    }
    if ((Get-Metric $multiOutput 'max_ms') -gt 250) {
        throw "Multiple partial responses delayed fast clients: $multiOutput"
    }
    Write-Output "FAIRNESS_MULTI_PARTIAL_FAST $multiOutput"
    for ($index = 0; $index -lt $slowClients.Count; $index++) {
        $slowOutput = Wait-EventClientExit $slowClients[$index] "multiple partial slow client $index" 5000
        if ($slowOutput -notmatch 'status=200 .*response_len=8086 .*complete=1 body_all_b=1') {
            throw "Multiple partial slow client $index failed: $slowOutput"
        }
        Write-Output "FAIRNESS_MULTI_PARTIAL_SLOW=$index $slowOutput"
    }
    $summary = Wait-EventServerSummary $server 'multiple partial fairness server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '16'
    Assert-SummaryField $summary 'closed_connections' '16'
    Assert-SummaryField $summary 'completed_requests' '16'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 4
    Assert-SummaryAtLeast $summary 'send_blocked_events' 4
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'request_deadline_closes', 'response_deadline_closes',
        'receive_errors', 'send_errors', 'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output "FAIRNESS_MULTI_PARTIAL_SUMMARY $($summary['line'])"
    Stop-EventProcess $server
    $server = $null

    $server = Start-EventServer -Port 18122 -ServerArgs @(
        '--capacity', '16',
        '--request-timeout', '2000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-requests', '101',
        '--max-runtime', '20000'
    )
    $slow = Start-EventClient @('slow-read', '18122', '/big', '512', '512', '20', '5000', '800', '0')
    $backgroundClients += $slow
    [void](Wait-EventClientLine $slow '^SLOW_READ_READY$' 5000)
    $cyclesOutput = Invoke-EventClient @('cycles', '18122', '100', '/fast', '5000') 30000
    if ($cyclesOutput -notmatch 'completed=100 failed=0') {
        throw "Connection churn failed during slow reader: $cyclesOutput"
    }
    Write-Output "FAIRNESS_CHURN_CYCLES $cyclesOutput"
    $slowOutput = Wait-EventClientExit $slow 'churn slow reader' 5000
    if ($slowOutput -notmatch 'status=200 .*response_len=8086 .*complete=1 body_all_b=1') {
        throw "Slow reader failed during connection churn: $slowOutput"
    }
    $summary = Wait-EventServerSummary $server 'connection churn fairness server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '101'
    Assert-SummaryField $summary 'closed_connections' '101'
    Assert-SummaryField $summary 'completed_requests' '101'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 1
    Assert-SummaryAtLeast $summary 'send_blocked_events' 1
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'request_deadline_closes', 'response_deadline_closes',
        'receive_errors', 'send_errors', 'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output "FAIRNESS_CHURN_SUMMARY $($summary['line'])"
    Stop-EventProcess $server
    $server = $null

    $server = Start-EventServer -Port 18123 -ServerArgs @(
        '--capacity', '40',
        '--request-timeout', '2000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--max-requests', '96',
        '--max-runtime', '20000'
    )
    for ($trial = 1; $trial -le 3; $trial++) {
        $multiOutput = Invoke-EventClient @('multi', '18123', '32', '/fast', '10000')
        if ($multiOutput -notmatch 'completed=32 failed=0') {
            throw "Simultaneous readiness trial $trial failed: $multiOutput"
        }
        Write-Output "FAIRNESS_SIMULTANEOUS_TRIAL=$trial $multiOutput"
    }
    $summary = Wait-EventServerSummary $server 'simultaneous readiness server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '96'
    Assert-SummaryField $summary 'closed_connections' '96'
    Assert-SummaryField $summary 'completed_requests' '96'
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'request_deadline_closes', 'response_deadline_closes',
        'receive_errors', 'send_errors', 'partial_response_sends', 'send_blocked_events',
        'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output "FAIRNESS_SIMULTANEOUS_SUMMARY $($summary['line'])"
    Stop-EventProcess $server
    $server = $null

    $server = Start-EventServer -Port 18124 -ServerArgs @(
        '--capacity', '4',
        '--request-timeout', '1000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-requests', '5',
        '--max-runtime', '20000'
    )
    $slowClients = @()
    for ($index = 0; $index -lt 4; $index++) {
        $client = Start-EventClient @('slow-read', '18124', '/big', '512', '512', '20', '5000', '700', '0')
        $backgroundClients += $client
        $slowClients += $client
    }
    foreach ($client in $slowClients) {
        [void](Wait-EventClientLine $client '^SLOW_READ_READY$' 5000)
    }
    $overflowOutput = Invoke-EventClient @('hold-until-close', '18124', '3000', '1')
    if ($overflowOutput -notmatch 'read_ok=1 response_len=0') {
        throw "Capacity pressure overflow client mismatch: $overflowOutput"
    }
    Write-Output "FAIRNESS_CAPACITY_PRESSURE_OVERFLOW $overflowOutput"
    for ($index = 0; $index -lt $slowClients.Count; $index++) {
        $slowOutput = Wait-EventClientExit $slowClients[$index] "capacity pressure slow client $index" 5000
        if ($slowOutput -notmatch 'status=200 .*response_len=8086 .*complete=1 body_all_b=1') {
            throw "Capacity pressure slow client $index failed: $slowOutput"
        }
        Write-Output "FAIRNESS_CAPACITY_PRESSURE_SLOW=$index $slowOutput"
    }
    $recoveryOutput = Invoke-EventClient @('request', '18124', '/fast')
    if ($recoveryOutput -notmatch 'status=200') {
        throw "Recovery request after capacity pressure failed: $recoveryOutput"
    }
    Write-Output "FAIRNESS_CAPACITY_PRESSURE_RECOVERY $recoveryOutput"
    $summary = Wait-EventServerSummary $server 'capacity pressure server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '6'
    Assert-SummaryField $summary 'rejected_connections' '1'
    Assert-SummaryField $summary 'closed_connections' '6'
    Assert-SummaryField $summary 'completed_requests' '5'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 4
    Assert-SummaryAtLeast $summary 'send_blocked_events' 4
    Assert-SummaryZero $summary @('parse_error_responses', 'handler_failures', 'serialization_failures',
        'request_deadline_closes', 'response_deadline_closes', 'receive_errors', 'send_errors',
        'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output "FAIRNESS_CAPACITY_PRESSURE_SUMMARY $($summary['line'])"
    Stop-EventProcess $server
    $server = $null

    Write-Output 'All event loop fairness checks passed'
} finally {
    foreach ($client in $backgroundClients) {
        Stop-EventProcess $client
    }
    Stop-EventProcess $server
}
