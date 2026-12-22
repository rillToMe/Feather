$ErrorActionPreference = 'Stop'

$serverPath = Join-Path $PSScriptRoot 'event_loop_server.exe'
$clientPath = Join-Path $PSScriptRoot 'event_loop_client.exe'
if (-not (Test-Path -LiteralPath $serverPath)) {
    throw "Missing event loop server executable: $serverPath"
}
if (-not (Test-Path -LiteralPath $clientPath)) {
    throw "Missing event loop client executable: $clientPath"
}

function Stop-EventServer {
    param([System.Diagnostics.Process]$Process)
    if ($null -ne $Process) {
        if (-not $Process.HasExited) {
            try { $Process.Kill($true) } catch { }
            try { [void]$Process.WaitForExit(2000) } catch { }
        }
        $Process.Dispose()
    }
}

function Start-EventServer {
    param(
        [int]$Port,
        [string[]]$ServerArgs
    )
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $serverPath
    $psi.Arguments = (@('--port', [string]$Port) + $ServerArgs) -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $psi
    [void]$process.Start()

    $readyTask = $process.StandardOutput.ReadLineAsync()
    if (-not $readyTask.Wait(5000)) {
        Stop-EventServer $process
        throw "Timed out waiting for event loop server on port $Port"
    }
    $readyLine = $readyTask.Result
    if ($process.HasExited) {
        $stderr = $process.StandardError.ReadToEnd()
        Stop-EventServer $process
        throw "Event loop server exited with code $($process.ExitCode): $stderr"
    }
    if ($null -eq $readyLine -or $readyLine -notmatch "^EVENT_SERVER_READY port=$Port ") {
        Stop-EventServer $process
        throw "Unexpected event loop server readiness line: $readyLine"
    }
    return $process
}

function Wait-EventServerSummary {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Name,
        [int]$TimeoutMs = 8000
    )
    if (-not $Process.WaitForExit($TimeoutMs)) {
        throw "$Name did not exit within $TimeoutMs ms"
    }
    $stdout = $Process.StandardOutput.ReadToEnd()
    $stderr = $Process.StandardError.ReadToEnd()
    if ($Process.ExitCode -ne 0) {
        throw "$Name exited with code $($Process.ExitCode): $stderr`n$stdout"
    }
    if (-not [string]::IsNullOrWhiteSpace($stderr)) {
        throw "$Name wrote to stderr: $stderr"
    }
    $summaryLine = ($stdout -split "`r?`n" | Where-Object { $_ -match '^EVENT_SERVER_SUMMARY ' } | Select-Object -Last 1)
    if (-not $summaryLine) {
        throw "$Name did not print a summary: $stdout"
    }
    $values = @{}
    $values['line'] = $summaryLine
    foreach ($token in ($summaryLine -split ' ')) {
        if ($token -match '^([a-z_]+)=(.+)$') {
            $values[$Matches[1]] = $Matches[2]
        }
    }
    return $values
}

function Wait-EventServerLine {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Pattern,
        [int]$TimeoutMs = 5000
    )
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ($true) {
        $remaining = [int]($deadline - [DateTime]::UtcNow).TotalMilliseconds
        if ($remaining -le 0) {
            throw "Timed out waiting for server line matching $Pattern"
        }
        $lineTask = $Process.StandardOutput.ReadLineAsync()
        if (-not $lineTask.Wait($remaining)) {
            throw "Timed out waiting for server line matching $Pattern"
        }
        $line = $lineTask.Result
        if ($null -eq $line) {
            throw "Server stdout closed while waiting for $Pattern"
        }
        if ($line -match $Pattern) {
            return $line
        }
        if (-not [string]::IsNullOrWhiteSpace($line)) {
            throw "Unexpected server output: $line"
        }
    }
}

function Assert-SummaryField {
    param(
        [hashtable]$Summary,
        [string]$Field,
        [string]$Expected
    )
    if (-not $Summary.ContainsKey($Field)) {
        throw "Missing summary field $Field in $($Summary['line'])"
    }
    if ([string]$Summary[$Field] -ne $Expected) {
        throw "Expected $Field=$Expected, got $($Summary[$Field]) in $($Summary['line'])"
    }
}

function Assert-SummaryAtLeast {
    param(
        [hashtable]$Summary,
        [string]$Field,
        [int]$Minimum
    )
    if (-not $Summary.ContainsKey($Field)) {
        throw "Missing summary field $Field in $($Summary['line'])"
    }
    $actual = [int]$Summary[$Field]
    if ($actual -lt $Minimum) {
        throw "Expected $Field >= $Minimum, got $actual in $($Summary['line'])"
    }
}

function Assert-SummaryZero {
    param(
        [hashtable]$Summary,
        [string[]]$Fields
    )
    foreach ($field in $Fields) {
        Assert-SummaryField -Summary $Summary -Field $field -Expected '0'
    }
}

function Get-Metric {
    param(
        [string]$Text,
        [string]$Name
    )
    if ($Text -notmatch ("(?:^|\s)" + [regex]::Escape($Name) + "=([0-9.]+)")) {
        throw "Missing metric $Name in: $Text"
    }
    return [double]$Matches[1]
}

function Invoke-EventClient {
    param(
        [string[]]$ClientArgs,
        [int]$TimeoutMs = 15000
    )
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $clientPath
    $psi.Arguments = $ClientArgs -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $psi
    [void]$process.Start()
    if (-not $process.WaitForExit($TimeoutMs)) {
        try { $process.Kill($true) } catch { }
        try { [void]$process.WaitForExit(1000) } catch { }
        $process.Dispose()
        throw "Event client timed out: $($ClientArgs -join ' ')"
    }
    $stdout = $process.StandardOutput.ReadToEnd()
    $stderr = $process.StandardError.ReadToEnd()
    $exitCode = $process.ExitCode
    $process.Dispose()
    $combined = ($stdout + "`n" + $stderr).Trim()
    if ($exitCode -ne 0) {
        throw "Event client failed ($($ClientArgs -join ' ')) exit=$exitCode`: $combined"
    }
    return $combined
}

function Start-EventClient {
    param([string[]]$ClientArgs)
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $clientPath
    $psi.Arguments = $ClientArgs -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $psi
    [void]$process.Start()
    return $process
}

function Wait-EventClientLine {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Pattern,
        [int]$TimeoutMs = 5000
    )
    $lineTask = $Process.StandardOutput.ReadLineAsync()
    if (-not $lineTask.Wait($TimeoutMs)) {
        throw "Timed out waiting for client line matching $Pattern"
    }
    $line = $lineTask.Result
    if ($null -eq $line -or $line -notmatch $Pattern) {
        throw "Unexpected client output while waiting for $Pattern`: $line"
    }
    return $line
}

function Wait-EventClientExit {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Label,
        [int]$TimeoutMs = 8000
    )
    if (-not $Process.WaitForExit($TimeoutMs)) {
        try { $Process.Kill($true) } catch { }
        try { [void]$Process.WaitForExit(1000) } catch { }
        throw "$Label timed out after $TimeoutMs ms"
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

$zeroErrorFields = @(
    'rejected_connections', 'parse_error_responses', 'handler_failures',
    'serialization_failures', 'request_deadline_closes', 'response_deadline_closes',
    'receive_errors', 'send_errors', 'peer_disconnects', 'accept_errors',
    'poll_errors', 'close_errors'
)

$server = $null
try {
    $server = Start-EventServer -Port 18084 -ServerArgs @(
        '--capacity', '32',
        '--request-timeout', '1200',
        '--response-timeout', '3000',
        '--poll-interval', '10',
        '--slow-ms', '350',
        '--max-requests', '35',
        '--max-runtime', '20000'
    )

    $multi = Invoke-EventClient @('multi', '18084', '8', '/fast', '5000')
    if ($multi -notmatch 'completed=8 failed=0') {
        throw "Concurrent multi request check failed: $multi"
    }

    $partialProcess = Start-EventClient @('partial', '18084', '350')
    [void](Wait-EventClientLine $partialProcess '^PARTIAL_SENT$' 3000)
    $fastDuringPartial = Invoke-EventClient @('request', '18084', '/fast')
    if ($fastDuringPartial -notmatch 'status=200') {
        throw "Fast request during partial request failed: $fastDuringPartial"
    }
    $fastDuringPartialMs = Get-Metric $fastDuringPartial 'elapsed_ms'
    if ($fastDuringPartialMs -gt 250) {
        throw "Fast request was blocked by partial request: $fastDuringPartial"
    }
    $partialOutput = Wait-EventClientExit $partialProcess 'partial client' 5000
    if ($partialOutput -notmatch 'PARTIAL status=200') {
        throw "Partial request completion failed: $partialOutput"
    }

    $malformed = Invoke-EventClient @('malformed', '18084')
    if ($malformed -notmatch 'status=400') {
        throw "Malformed request check failed: $malformed"
    }

    $handlerFailure = Invoke-EventClient @('status', '18084', '/fail', '500')
    if ($handlerFailure -notmatch 'status=500') {
        throw "Handler failure response check failed: $handlerFailure"
    }

    $bigResponse = Invoke-EventClient @('slow-reader', '18084', '150', '/big', '5000')
    if ($bigResponse -notmatch 'status=200') {
        throw "Large response check failed: $bigResponse"
    }
    if ((Get-Metric $bigResponse 'response_len') -le 8000) {
        throw "Large response was truncated: $bigResponse"
    }

    $cycles = Invoke-EventClient @('cycles', '18084', '20', '/fast') 30000
    if ($cycles -notmatch 'completed=20 failed=0') {
        throw "Repeated connection cycle check failed: $cycles"
    }

    $slowProcess = Start-EventClient @('request', '18084', '/slow')
    [void](Wait-EventServerLine $server '^SLOW_HANDLER_START$' 5000)
    $fastDuringSlow = Invoke-EventClient @('request', '18084', '/fast')
    if ($fastDuringSlow -notmatch 'status=200') {
        throw "Fast request during slow handler failed: $fastDuringSlow"
    }
    $fastDuringSlowMs = Get-Metric $fastDuringSlow 'elapsed_ms'
    if ($fastDuringSlowMs -lt 250) {
        throw "Fast request did not observe synchronous handler blocking: $fastDuringSlow"
    }
    $slowOutput = Wait-EventClientExit $slowProcess 'slow request client' 5000
    if ($slowOutput -notmatch 'status=200') {
        throw "Slow handler request failed: $slowOutput"
    }
    if ((Get-Metric $slowOutput 'elapsed_ms') -lt 300) {
        throw "Slow handler did not run for expected duration: $slowOutput"
    }

    $summary = Wait-EventServerSummary $server 'main integration server' 10000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '35'
    Assert-SummaryField $summary 'closed_connections' '35'
    Assert-SummaryField $summary 'completed_requests' '35'
    Assert-SummaryField $summary 'parse_error_responses' '1'
    Assert-SummaryField $summary 'handler_failures' '1'
    Assert-SummaryZero $summary @('rejected_connections', 'serialization_failures', 'request_deadline_closes',
        'response_deadline_closes', 'receive_errors', 'send_errors', 'peer_disconnects',
        'accept_errors', 'poll_errors', 'close_errors')
    Stop-EventServer $server
    $server = $null

    $server = Start-EventServer -Port 18085 -ServerArgs @(
        '--capacity', '8',
        '--request-timeout', '300',
        '--response-timeout', '3000',
        '--poll-interval', '10',
        '--slow-ms', '800',
        '--max-requests', '0',
        '--max-runtime', '4000'
    )

    $idleOutput = Invoke-EventClient @('hold-until-close', '18085', '1500', '0')
    if ($idleOutput -notmatch 'read_ok=1 response_len=0') {
        throw "Idle request timeout output check failed: $idleOutput"
    }
    $idleElapsed = Get-Metric $idleOutput 'elapsed_ms'
    if ($idleElapsed -lt 200 -or $idleElapsed -gt 900) {
        throw "Idle request timeout closed at unexpected time: $idleOutput"
    }

    $trickleOutput = Invoke-EventClient @('trickle', '18085', '24', '40', '2000')
    if ($trickleOutput -notmatch 'read_ok=1 response_len=0') {
        throw "Trickle deadline output check failed: $trickleOutput"
    }
    $trickleClosedMs = Get-Metric $trickleOutput 'closed_ms'
    if ($trickleClosedMs -lt 200 -or $trickleClosedMs -gt 800) {
        throw "Trickle request deadline was extended or closed early: $trickleOutput"
    }

    $fastOne = Invoke-EventClient @('request', '18085', '/fast')
    if ($fastOne -notmatch 'status=200') {
        throw "Post-timeout fast request failed: $fastOne"
    }

    $disconnectRequest = Invoke-EventClient @('disconnect-request', '18085')
    if ($disconnectRequest -notmatch 'DISCONNECT_REQUEST_SENT') {
        throw "Disconnect during request check failed: $disconnectRequest"
    }

    $fastTwo = Invoke-EventClient @('request', '18085', '/fast')
    if ($fastTwo -notmatch 'status=200') {
        throw "Post-disconnect fast request failed: $fastTwo"
    }

    $disconnectPending = Invoke-EventClient @('disconnect-pending', '18085', '/slow', '200')
    if ($disconnectPending -notmatch 'DISCONNECT_PENDING_CLOSED') {
        throw "Disconnect pending response check failed: $disconnectPending"
    }

    $disconnectResponse = Invoke-EventClient @('disconnect-response', '18085')
    if ($disconnectResponse -notmatch 'DISCONNECT_RESPONSE_CLOSED') {
        throw "Disconnect during response check failed: $disconnectResponse"
    }

    $fastThree = Invoke-EventClient @('request', '18085', '/fast')
    if ($fastThree -notmatch 'status=200') {
        throw "Final post-disconnect fast request failed: $fastThree"
    }

    $summary = Wait-EventServerSummary $server 'timeout and disconnect server' 8000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '8'
    Assert-SummaryField $summary 'closed_connections' '8'
    $completedRequests = [int]$summary['completed_requests']
    if ($completedRequests -lt 3 -or $completedRequests -gt 5) {
        throw "Expected completed_requests in 3..5, got $completedRequests in $($summary['line'])"
    }
    Assert-SummaryField $summary 'request_deadline_closes' '2'
    Assert-SummaryAtLeast $summary 'send_errors' 1
    if ([int]$summary['receive_errors'] + [int]$summary['peer_disconnects'] -lt 1) {
        throw "Disconnect during request was not observed in $($summary['line'])"
    }
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'serialization_failures', 'response_deadline_closes', 'accept_errors', 'poll_errors', 'close_errors')
    Stop-EventServer $server
    $server = $null

    $server = Start-EventServer -Port 18086 -ServerArgs @(
        '--capacity', '2',
        '--request-timeout', '400',
        '--response-timeout', '1000',
        '--poll-interval', '10',
        '--max-runtime', '1600'
    )

    $holdProcesses = @()
    for ($i = 0; $i -lt 3; $i++) {
        $holdProcesses += Start-EventClient @('hold-until-close', '18086', '2000', '1')
    }
    foreach ($holdProcess in $holdProcesses) {
        [void](Wait-EventClientLine $holdProcess '^HOLD_ACTIVE$' 3000)
    }
    for ($i = 0; $i -lt 3; $i++) {
        $holdOutput = Wait-EventClientExit $holdProcesses[$i] "overflow hold client $i" 5000
        if ($holdOutput -notmatch 'read_ok=1 response_len=0') {
            throw "Overflow hold client output check failed: $holdOutput"
        }
    }

    $summary = Wait-EventServerSummary $server 'capacity overflow server' 6000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '3'
    Assert-SummaryField $summary 'rejected_connections' '1'
    Assert-SummaryField $summary 'closed_connections' '3'
    Assert-SummaryField $summary 'completed_requests' '0'
    Assert-SummaryField $summary 'request_deadline_closes' '2'
    Assert-SummaryZero $summary @('parse_error_responses', 'handler_failures', 'serialization_failures',
        'response_deadline_closes', 'receive_errors', 'send_errors', 'peer_disconnects',
        'accept_errors', 'poll_errors', 'close_errors')
    Stop-EventServer $server
    $server = $null

    $server = Start-EventServer -Port 18087 -ServerArgs @(
        '--capacity', '2',
        '--max-response-len', '32',
        '--request-timeout', '1000',
        '--response-timeout', '1000',
        '--poll-interval', '10',
        '--max-runtime', '1500'
    )

    $serializationOutput = Invoke-EventClient @('expect-close', '18087', '/fast')
    if ($serializationOutput -notmatch 'read_ok=1 response_len=0') {
        throw "Serialization failure close check failed: $serializationOutput"
    }

    $summary = Wait-EventServerSummary $server 'serialization failure server' 5000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '1'
    Assert-SummaryField $summary 'closed_connections' '1'
    Assert-SummaryField $summary 'completed_requests' '0'
    Assert-SummaryField $summary 'serialization_failures' '1'
    Assert-SummaryZero $summary @('rejected_connections', 'parse_error_responses', 'handler_failures',
        'request_deadline_closes', 'response_deadline_closes', 'receive_errors', 'send_errors',
        'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Stop-EventServer $server
    $server = $null

    $server = Start-EventServer -Port 18088 -ServerArgs @(
        '--capacity', '2',
        '--max-request-len', '64',
        '--request-timeout', '1000',
        '--response-timeout', '1000',
        '--poll-interval', '10',
        '--max-requests', '2',
        '--max-runtime', '5000'
    )

    $oversized = Invoke-EventClient @('oversized', '18088', '64')
    if ($oversized -notmatch 'status=413') {
        throw "Oversized request limit check failed: $oversized"
    }

    $malformed = Invoke-EventClient @('malformed', '18088')
    if ($malformed -notmatch 'status=400') {
        throw "Bounded malformed request check failed: $malformed"
    }

    $summary = Wait-EventServerSummary $server 'request limit server' 6000
    Assert-SummaryField $summary 'ok' 'true'
    Assert-SummaryField $summary 'error' '0'
    Assert-SummaryField $summary 'accepted_connections' '2'
    Assert-SummaryField $summary 'closed_connections' '2'
    Assert-SummaryField $summary 'completed_requests' '2'
    Assert-SummaryField $summary 'parse_error_responses' '2'
    Assert-SummaryZero $summary @('rejected_connections', 'handler_failures', 'serialization_failures',
        'request_deadline_closes', 'response_deadline_closes', 'receive_errors', 'send_errors',
        'peer_disconnects', 'accept_errors', 'poll_errors', 'close_errors')
    Stop-EventServer $server
    $server = $null

    Write-Output 'All event loop integration checks passed'
} finally {
    Stop-EventServer $server
}
