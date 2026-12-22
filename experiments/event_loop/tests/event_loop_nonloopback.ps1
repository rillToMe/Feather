$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'event_loop_milestone10_helpers.ps1')

$address = Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object {
        $_.AddressState -eq 'Preferred' -and
        $_.IPAddress -notlike '127.*' -and
        $_.IPAddress -notlike '169.254.*'
    } |
    Select-Object -First 1 -ExpandProperty IPAddress
if (-not $address) {
    Write-Output 'NONLOOPBACK_SKIPPED no preferred non-loopback IPv4 interface'
    exit 0
}
Write-Output "NONLOOPBACK_ADDRESS=$address note=same-host-non-loopback-interface"

$previousAddress = $env:EVENT_LOOP_CLIENT_ADDR
$env:EVENT_LOOP_CLIENT_ADDR = $address
$server = $null
$backgroundClients = @()
try {
    $server = Start-EventServer -Port 18140 -ServerArgs @(
        '--bind-ip', $address,
        '--capacity', '8',
        '--request-timeout', '1000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--test-send-buffer-bytes', '512',
        '--max-requests', '22',
        '--max-runtime', '30000'
    )

    $slow = Start-EventClient @('slow-read', '18140', '/big', '512', '512', '15', '5000', '600', '0')
    $backgroundClients += $slow
    [void](Wait-EventClientLine $slow '^SLOW_READ_READY$' 5000)
    $multiOutput = Invoke-EventClient @('multi', '18140', '4', '/fast', '5000')
    if ($multiOutput -notmatch 'completed=4 failed=0') {
        throw "Non-loopback fast multi failed during slow reader: $multiOutput"
    }
    $slowOutput = Wait-EventClientExit $slow 'non-loopback slow reader' 5000
    if ($slowOutput -notmatch 'status=200 .*response_len=8086 .*complete=1 body_all_b=1') {
        throw "Non-loopback slow reader failed: $slowOutput"
    }
    Write-Output "NONLOOPBACK_SLOW_CONCURRENT $multiOutput"
    Write-Output "NONLOOPBACK_SLOW_CLIENT $slowOutput"

    $multi8 = Invoke-EventClient @('multi', '18140', '8', '/fast', '5000')
    if ($multi8 -notmatch 'completed=8 failed=0') {
        throw "Non-loopback concurrent multi failed: $multi8"
    }
    Write-Output "NONLOOPBACK_CONCURRENT $multi8"

    $disconnect = Invoke-EventClient @('disconnect-response', '18140', '100')
    if ($disconnect -notmatch 'DISCONNECT_RESPONSE_CLOSED after_read=64 hold_ms=100') {
        throw "Non-loopback partial disconnect failed: $disconnect"
    }
    Write-Output "NONLOOPBACK_DISCONNECT $disconnect"

    $slowClients = @()
    for ($index = 0; $index -lt 8; $index++) {
        $client = Start-EventClient @('slow-read', '18140', '/big', '512', '512', '10', '5000', '2000', '0')
        $backgroundClients += $client
        $slowClients += $client
    }
    foreach ($client in $slowClients) {
        [void](Wait-EventClientLine $client '^SLOW_READ_READY$' 6000)
    }
    $overflow = Invoke-EventClient @('hold-until-close', '18140', '3000', '1')
    if ($overflow -notmatch 'read_ok=1 response_len=0') {
        throw "Non-loopback capacity overflow mismatch: $overflow"
    }
    Write-Output "NONLOOPBACK_CAPACITY_OVERFLOW $overflow"
    for ($index = 0; $index -lt $slowClients.Count; $index++) {
        $clientOutput = Wait-EventClientExit $slowClients[$index] "non-loopback saturation slow client $index" 7000
        if ($clientOutput -notmatch 'status=200 .*response_len=8086 .*complete=1 body_all_b=1') {
            throw "Non-loopback saturation slow client $index failed: $clientOutput"
        }
    }
    $recovery = Invoke-EventClient @('request', '18140', '/fast')
    if ($recovery -notmatch 'status=200') {
        throw "Non-loopback capacity recovery failed: $recovery"
    }
    Write-Output "NONLOOPBACK_CAPACITY_RECOVERY $recovery"

    $summary = Wait-EventServerSummary $server 'non-loopback server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '24'
    Assert-SummaryField $summary 'rejected_connections' '1'
    Assert-SummaryField $summary 'closed_connections' '24'
    Assert-SummaryField $summary 'completed_requests' '22'
    Assert-SummaryAtLeast $summary 'partial_response_sends' 9
    Assert-SummaryAtLeast $summary 'send_blocked_events' 9
    Assert-SummaryAtLeast $summary 'send_errors' 1
    Assert-SummaryZero $summary @('parse_error_responses', 'handler_failures', 'serialization_failures',
        'request_deadline_closes', 'response_deadline_closes', 'receive_errors',
        'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Write-Output "NONLOOPBACK_SUMMARY $($summary['line'])"
    Stop-EventProcess $server
    $server = $null
    Write-Output 'All non-loopback local-address checks passed (not two-machine validation)'
} finally {
    foreach ($client in $backgroundClients) {
        Stop-EventProcess $client
    }
    Stop-EventProcess $server
    if ($null -eq $previousAddress) {
        Remove-Item Env:EVENT_LOOP_CLIENT_ADDR -ErrorAction SilentlyContinue
    } else {
        $env:EVENT_LOOP_CLIENT_ADDR = $previousAddress
    }
}
