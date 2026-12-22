$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'event_loop_milestone10_helpers.ps1')

$server = $null
$backgroundClients = @()
try {
    $server = Start-EventServer -Port 18160 -ServerArgs @(
        '--capacity', '1',
        '--request-timeout', '5000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-requests', '1',
        '--max-runtime', '10000'
    )
    $slow = Start-EventClient @('slow-read', '18160', '/big', '512', '512', '10', '5000', '1000', '0')
    $backgroundClients += $slow
    [void](Wait-EventClientLine $slow '^SLOW_READ_READY$' 5000)

    $idleOverflow = Invoke-EventClient @('hold-until-close', '18160', '1000', '0')
    if ($idleOverflow -notmatch 'read_ok=1 response_len=0 error=0') {
        throw "Idle overflow rejection mismatch: $idleOverflow"
    }
    $idleError = Get-Metric $idleOverflow 'raw_error'
    $idleElapsed = Get-Metric $idleOverflow 'elapsed_ms'

    $partialOverflow = Invoke-EventClient @('hold-until-close', '18160', '1000', '1')
    if ($partialOverflow -notmatch 'read_ok=1 response_len=0 error=0') {
        throw "Partial-request overflow rejection mismatch: $partialOverflow"
    }
    $partialError = Get-Metric $partialOverflow 'raw_error'
    $partialElapsed = Get-Metric $partialOverflow 'elapsed_ms'

    $slowOutput = Wait-EventClientExit $slow 'overload slow reader' 5000
    if ($slowOutput -notmatch 'response_len=8086 .*complete=1 body_all_b=1') {
        throw "Occupied connection failed after overflow rejection: $slowOutput"
    }
    $summary = Wait-EventServerSummary $server 'overload policy server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '3'
    Assert-SummaryField $summary 'rejected_connections' '2'
    Assert-SummaryField $summary 'closed_connections' '3'
    Assert-SummaryField $summary 'completed_requests' '1'
    Assert-SummaryZero $summary @('parse_error_responses', 'handler_failures', 'serialization_failures',
        'request_deadline_closes', 'response_deadline_closes', 'receive_errors', 'send_errors',
        'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output ("OVERLOAD_IDLE raw_error={0:F0} elapsed_ms={1:F3} output={2}" -f $idleError, $idleElapsed, $idleOverflow)
    Write-Output ("OVERLOAD_PARTIAL raw_error={0:F0} elapsed_ms={1:F3} output={2}" -f $partialError, $partialElapsed, $partialOverflow)
    Write-Output "OVERLOAD_SUMMARY $($summary['line'])"
    Write-Output ("OVERLOAD_COMPARISON idle_reset={0} partial_reset={1}" -f ($idleError -ne 0), ($partialError -ne 0))
    Stop-EventProcess $server
    $server = $null
    Write-Output 'All event loop overload-policy checks passed'
} finally {
    foreach ($client in $backgroundClients) {
        Stop-EventProcess $client
    }
    Stop-EventProcess $server
}
