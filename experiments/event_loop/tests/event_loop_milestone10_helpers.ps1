$script:EventLoopTestRoot = $PSScriptRoot
$script:EventLoopServerExe = Join-Path $PSScriptRoot 'event_loop_server.exe'
$script:EventLoopClientExe = Join-Path $PSScriptRoot 'event_loop_client.exe'

function Stop-EventProcess {
    param([System.Diagnostics.Process]$Process)
    if ($null -ne $Process) {
        try {
            if (-not $Process.HasExited) {
                try { $Process.Kill($true) } catch { }
                try { [void]$Process.WaitForExit(2000) } catch { }
            }
        } catch { }
        try { $Process.Dispose() } catch { }
    }
}

function Start-EventServer {
    param(
        [int]$Port,
        [string[]]$ServerArgs
    )
    if (-not (Test-Path -LiteralPath $script:EventLoopServerExe)) {
        throw "Missing event loop server executable: $script:EventLoopServerExe"
    }
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $script:EventLoopServerExe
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
        Stop-EventProcess $process
        throw "Timed out waiting for event loop server on port $Port"
    }
    $readyLine = $readyTask.Result
    if ($process.HasExited) {
        $stderr = $process.StandardError.ReadToEnd()
        Stop-EventProcess $process
        throw "Event loop server exited with code $($process.ExitCode): $stderr"
    }
    if ($null -eq $readyLine -or $readyLine -notmatch "^EVENT_SERVER_READY port=$Port ") {
        Stop-EventProcess $process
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

function Start-EventClient {
    param([string[]]$ClientArgs)
    if (-not (Test-Path -LiteralPath $script:EventLoopClientExe)) {
        throw "Missing event loop client executable: $script:EventLoopClientExe"
    }
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $script:EventLoopClientExe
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

function Invoke-EventClient {
    param(
        [string[]]$ClientArgs,
        [int]$TimeoutMs = 15000
    )
    $process = Start-EventClient $ClientArgs
    $stdout = Wait-EventClientExit $process ($ClientArgs -join ' ') $TimeoutMs
    return $stdout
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
        Stop-EventProcess $Process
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

function Get-TextMetric {
    param(
        [string]$Text,
        [string]$Name
    )
    if ($Text -notmatch ("(?:^|\s)" + [regex]::Escape($Name) + "=([^\s]+)")) {
        throw "Missing metric $Name in: $Text"
    }
    return [string]$Matches[1]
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
