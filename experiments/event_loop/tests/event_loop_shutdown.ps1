$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'event_loop_milestone10_helpers.ps1')

$server = $null
$backgroundClients = @()
try {
    $server = Start-EventServer -Port 18170 -ServerArgs @(
        '--capacity', '4',
        '--request-timeout', '5000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-runtime', '2000'
    )
    $shutdownTimer = [System.Diagnostics.Stopwatch]::StartNew()

    $idleHold = Start-EventClient @('hold-until-close', '18170', '8000', '0')
    $backgroundClients += $idleHold
    [void](Wait-EventClientLine $idleHold '^HOLD_ACTIVE$' 3000)
    $partialHold = Start-EventClient @('hold-until-close', '18170', '8000', '1')
    $backgroundClients += $partialHold
    [void](Wait-EventClientLine $partialHold '^HOLD_ACTIVE$' 3000)

    $slowReaders = @()
    for ($index = 0; $index -lt 2; $index++) {
        $reader = Start-EventClient @('slow-read', '18170', '/big', '512', '256', '150', '8000', '0', '1')
        $backgroundClients += $reader
        $slowReaders += $reader
    }
    foreach ($reader in $slowReaders) {
        [void](Wait-EventClientLine $reader '^SLOW_READ_READY$' 4000)
    }

    $summary = Wait-EventServerSummary $server 'shutdown server' 6000
    $shutdownTimer.Stop()
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '4'
    Assert-SummaryField $summary 'rejected_connections' '0'
    Assert-SummaryField $summary 'closed_connections' '4'
    Assert-SummaryField $summary 'completed_requests' '0'
    Assert-SummaryZero $summary @('parse_error_responses', 'handler_failures', 'serialization_failures',
        'request_deadline_closes', 'response_deadline_closes', 'receive_errors', 'send_errors',
        'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    $activeConnections = [int]$summary['accepted_connections'] - [int]$summary['closed_connections']
    if ($activeConnections -ne 0) {
        throw "Active connection state survived shutdown: $activeConnections"
    }
    Write-Output ("SHUTDOWN_SERVER elapsed_ms={0:F3} active={1} summary={2}" -f `
        $shutdownTimer.Elapsed.TotalMilliseconds, $activeConnections, $summary['line'])

    $idleOutput = Wait-EventClientExit $idleHold 'shutdown idle hold client' 8000
    if ($idleOutput -notmatch 'read_ok=1 response_len=0') {
        throw "Idle shutdown client mismatch: $idleOutput"
    }
    Write-Output "SHUTDOWN_IDLE $idleOutput"
    $partialOutput = Wait-EventClientExit $partialHold 'shutdown partial request client' 8000
    if ($partialOutput -notmatch 'read_ok=1 response_len=0') {
        throw "Partial request shutdown client mismatch: $partialOutput"
    }
    Write-Output "SHUTDOWN_PARTIAL_REQUEST $partialOutput"
    for ($index = 0; $index -lt $slowReaders.Count; $index++) {
        $readerOutput = Wait-EventClientExit $slowReaders[$index] "shutdown slow reader $index" 8000
        if ($readerOutput -notmatch 'complete=0') {
            throw "Shutdown slow reader $index unexpectedly completed: $readerOutput"
        }
        $readerLen = Get-Metric $readerOutput 'response_len'
        if ($readerLen -le 0 -or $readerLen -ge 8086) {
            throw "Shutdown slow reader $index had unexpected length: $readerOutput"
        }
        Write-Output "SHUTDOWN_PARTIAL_RESPONSE=$index $readerOutput"
    }

    Stop-EventProcess $server
    $server = $null
    Write-Output 'All event loop shutdown checks passed'
} finally {
    foreach ($client in $backgroundClients) {
        Stop-EventProcess $client
    }
    Stop-EventProcess $server
}
