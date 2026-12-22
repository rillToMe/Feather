$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'event_loop_milestone10_helpers.ps1')

$server = $null
$backgroundClients = @()
try {
    $server = Start-EventServer -Port 18150 -ServerArgs @(
        '--capacity', '8',
        '--request-timeout', '3000',
        '--response-timeout', '3000',
        '--poll-interval', '5',
        '--slow-ms', '400',
        '--max-requests', '2',
        '--max-runtime', '10000'
    )
    $slow = Start-EventClient @('request', '18150', '/slow')
    $backgroundClients += $slow
    [void](Wait-EventServerLine $server '^SLOW_HANDLER_START$' 5000)
    $fastOutput = Invoke-EventClient @('request', '18150', '/fast')
    if ($fastOutput -notmatch 'status=200') {
        throw "Fast request during handler failed: $fastOutput"
    }
    $fastMs = Get-Metric $fastOutput 'elapsed_ms'
    if ($fastMs -lt 250) {
        throw "Fast request did not observe synchronous handler block: $fastOutput"
    }
    $slowOutput = Wait-EventClientExit $slow 'single slow handler client' 5000
    if ($slowOutput -notmatch 'status=200') {
        throw "Slow handler request failed: $slowOutput"
    }
    $slowMs = Get-Metric $slowOutput 'elapsed_ms'
    if ($slowMs -lt 350) {
        throw "Slow handler duration too short: $slowOutput"
    }
    $summary = Wait-EventServerSummary $server 'single slow handler server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '2'
    Assert-SummaryField $summary 'closed_connections' '2'
    Assert-SummaryField $summary 'completed_requests' '2'
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'request_deadline_closes', 'response_deadline_closes',
        'receive_errors', 'send_errors', 'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output ("HANDLER_SINGLE fast_ms={0:F3} slow_ms={1:F3} summary={2}" -f $fastMs, $slowMs, $summary['line'])
    Stop-EventProcess $server
    $server = $null

    $server = Start-EventServer -Port 18151 -ServerArgs @(
        '--capacity', '8',
        '--request-timeout', '3000',
        '--response-timeout', '3000',
        '--poll-interval', '5',
        '--slow-ms', '300',
        '--max-requests', '3',
        '--max-runtime', '10000'
    )
    $multi = Start-EventClient @('multi', '18151', '2', '/slow', '5000')
    $backgroundClients += $multi
    [void](Wait-EventServerLine $server '^SLOW_HANDLER_START$' 5000)
    $fastOutput = Invoke-EventClient @('request', '18151', '/fast')
    if ($fastOutput -notmatch 'status=200') {
        throw "Fast request during multiple slow handlers failed: $fastOutput"
    }
    $fastMs = Get-Metric $fastOutput 'elapsed_ms'
    if ($fastMs -lt 420) {
        throw "Fast request did not observe two synchronous handlers: $fastOutput"
    }
    $multiOutput = Wait-EventClientExit $multi 'multiple slow handler client' 10000
    if ($multiOutput -notmatch 'completed=2 failed=0') {
        throw "Multiple slow handler requests failed: $multiOutput"
    }
    $slowMaxMs = Get-Metric $multiOutput 'max_ms'
    $summary = Wait-EventServerSummary $server 'multiple slow handler server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '3'
    Assert-SummaryField $summary 'closed_connections' '3'
    Assert-SummaryField $summary 'completed_requests' '3'
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'request_deadline_closes', 'response_deadline_closes',
        'receive_errors', 'send_errors', 'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output ("HANDLER_MULTIPLE fast_ms={0:F3} slow_max_ms={1:F3} multi={2} summary={3}" -f `
        $fastMs, $slowMaxMs, $multiOutput, $summary['line'])
    Stop-EventProcess $server
    $server = $null

    $server = Start-EventServer -Port 18152 -ServerArgs @(
        '--capacity', '4',
        '--request-timeout', '250',
        '--response-timeout', '3000',
        '--poll-interval', '5',
        '--slow-ms', '600',
        '--max-requests', '2',
        '--max-runtime', '10000'
    )
    $hold = Start-EventClient @('hold-until-close', '18152', '3000', '1')
    $backgroundClients += $hold
    [void](Wait-EventClientLine $hold '^HOLD_ACTIVE$' 3000)
    $slow = Start-EventClient @('request', '18152', '/slow')
    $backgroundClients += $slow
    [void](Wait-EventServerLine $server '^SLOW_HANDLER_START$' 5000)
    $holdOutput = Wait-EventClientExit $hold 'deadline-during-handler hold client' 5000
    if ($holdOutput -notmatch 'read_ok=1 response_len=0') {
        throw "Held partial request did not close at delayed deadline: $holdOutput"
    }
    $holdElapsed = Get-Metric $holdOutput 'elapsed_ms'
    if ($holdElapsed -lt 450) {
        throw "Request deadline was not delayed by handler execution: $holdOutput"
    }
    $slowOutput = Wait-EventClientExit $slow 'deadline-during-handler slow client' 5000
    if ($slowOutput -notmatch 'status=200') {
        throw "Slow handler during deadline test failed: $slowOutput"
    }
    $fastRecovery = Invoke-EventClient @('request', '18152', '/fast')
    if ($fastRecovery -notmatch 'status=200') {
        throw "Recovery request after delayed request deadline failed: $fastRecovery"
    }
    $summary = Wait-EventServerSummary $server 'request deadline during handler server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '3'
    Assert-SummaryField $summary 'closed_connections' '3'
    Assert-SummaryField $summary 'completed_requests' '2'
    Assert-SummaryField $summary 'request_deadline_closes' '1'
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'response_deadline_closes', 'receive_errors', 'send_errors',
        'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output ("HANDLER_REQUEST_DEADLINE hold_elapsed_ms={0:F3} hold={1} slow={2} summary={3}" -f `
        $holdElapsed, $holdOutput, $slowOutput, $summary['line'])
    Stop-EventProcess $server
    $server = $null

    $server = Start-EventServer -Port 18153 -ServerArgs @(
        '--capacity', '4',
        '--request-timeout', '3000',
        '--response-timeout', '250',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--slow-ms', '600',
        '--max-requests', '2',
        '--max-runtime', '10000'
    )
    $slowReader = Start-EventClient @('slow-read', '18153', '/big', '512', '256', '20', '5000', '0', '1')
    $backgroundClients += $slowReader
    [void](Wait-EventClientLine $slowReader '^SLOW_READ_READY$' 5000)
    $slow = Start-EventClient @('request', '18153', '/slow')
    $backgroundClients += $slow
    [void](Wait-EventServerLine $server '^SLOW_HANDLER_START$' 5000)
    $readerOutput = Wait-EventClientExit $slowReader 'response deadline during handler slow reader' 8000
    if ($readerOutput -notmatch 'complete=0') {
        throw "Response deadline slow reader unexpectedly completed: $readerOutput"
    }
    $readerLen = Get-Metric $readerOutput 'response_len'
    if ($readerLen -le 0 -or $readerLen -ge 8086) {
        throw "Response deadline slow reader got unexpected length: $readerOutput"
    }
    $readerElapsed = Get-Metric $readerOutput 'elapsed_ms'
    if ($readerElapsed -lt 450) {
        throw "Response deadline close was not delayed by handler execution: $readerOutput"
    }
    $slowOutput = Wait-EventClientExit $slow 'response-deadline handler slow client' 5000
    if ($slowOutput -notmatch 'status=200') {
        throw "Slow handler during response deadline test failed: $slowOutput"
    }
    $fastRecovery = Invoke-EventClient @('request', '18153', '/fast')
    if ($fastRecovery -notmatch 'status=200') {
        throw "Recovery request after delayed response deadline failed: $fastRecovery"
    }
    $summary = Wait-EventServerSummary $server 'response deadline during handler server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '3'
    Assert-SummaryField $summary 'closed_connections' '3'
    Assert-SummaryField $summary 'completed_requests' '2'
    Assert-SummaryField $summary 'response_deadline_closes' '1'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 1
    Assert-SummaryAtLeast $summary 'send_blocked_events' 1
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'request_deadline_closes', 'receive_errors', 'send_errors',
        'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output ("HANDLER_RESPONSE_DEADLINE reader_elapsed_ms={0:F3} reader={1} slow={2} summary={3}" -f `
        $readerElapsed, $readerOutput, $slowOutput, $summary['line'])
    Stop-EventProcess $server
    $server = $null

    Write-Output 'All event loop synchronous-handler checks passed'
} finally {
    foreach ($client in $backgroundClients) {
        Stop-EventProcess $client
    }
    Stop-EventProcess $server
}
