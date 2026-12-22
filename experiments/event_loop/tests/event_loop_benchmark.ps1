$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$serverPath = Join-Path $PSScriptRoot 'event_loop_server.exe'
$clientPath = Join-Path $PSScriptRoot 'event_loop_client.exe'
$baselinePath = Join-Path $repoRoot 'tests\reliability_server.exe'
foreach ($required in @($serverPath, $clientPath, $baselinePath)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "Missing benchmark executable: $required"
    }
}

function Stop-ProcessTree {
    param([System.Diagnostics.Process]$Process)
    if ($null -ne $Process) {
        if (-not $Process.HasExited) {
            try { $Process.Kill($true) } catch { }
            try { [void]$Process.WaitForExit(2000) } catch { }
        }
        $Process.Dispose()
    }
}

function Start-ProcessWithOutput {
    param(
        [string]$FilePath,
        [string]$Arguments
    )
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FilePath
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $psi
    [void]$process.Start()
    return $process
}

function Start-EventServer {
    param(
        [int]$Port,
        [string[]]$ServerArgs
    )
    $process = Start-ProcessWithOutput -FilePath $serverPath -Arguments ((@('--port', [string]$Port) + $ServerArgs) -join ' ')
    $readyTask = $process.StandardOutput.ReadLineAsync()
    if (-not $readyTask.Wait(5000)) {
        Stop-ProcessTree $process
        throw "Timed out waiting for event server on port $Port"
    }
    $readyLine = $readyTask.Result
    if ($process.HasExited -or $null -eq $readyLine -or $readyLine -notmatch "^EVENT_SERVER_READY port=$Port ") {
        Stop-ProcessTree $process
        throw "Unexpected event server readiness: $readyLine"
    }
    return $process
}

function Start-BaselineServer {
    param([int]$Port)
    $process = Start-ProcessWithOutput -FilePath $baselinePath -Arguments ([string]$Port)
    $readyTask = $process.StandardOutput.ReadLineAsync()
    if (-not $readyTask.Wait(5000)) {
        Stop-ProcessTree $process
        throw 'Timed out waiting for baseline server readiness'
    }
    $readyLine = $readyTask.Result
    if ($process.HasExited -or $null -eq $readyLine -or $readyLine -notmatch 'RELIABILITY_SERVER_READY') {
        Stop-ProcessTree $process
        throw "Unexpected baseline server readiness: $readyLine"
    }
    return $process
}

function Invoke-Client {
    param(
        [string[]]$ClientArgs,
        [int]$TimeoutMs = 15000
    )
    $process = Start-ProcessWithOutput -FilePath $clientPath -Arguments ($ClientArgs -join ' ')
    if (-not $process.WaitForExit($TimeoutMs)) {
        Stop-ProcessTree $process
        throw "Client timed out: $($ClientArgs -join ' ')"
    }
    $stdout = $process.StandardOutput.ReadToEnd().Trim()
    $stderr = $process.StandardError.ReadToEnd().Trim()
    $exitCode = $process.ExitCode
    $process.Dispose()
    if ($exitCode -ne 0) {
        throw "Client failed ($($ClientArgs -join ' ')) exit=$exitCode $stdout $stderr"
    }
    return $stdout
}

function Start-Client {
    param([string[]]$ClientArgs)
    return Start-ProcessWithOutput -FilePath $clientPath -Arguments ($ClientArgs -join ' ')
}

function Wait-ClientLine {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Pattern,
        [int]$TimeoutMs = 5000
    )
    $task = $Process.StandardOutput.ReadLineAsync()
    if (-not $task.Wait($TimeoutMs)) {
        throw "Timed out waiting for client line matching $Pattern"
    }
    $line = $task.Result
    if ($null -eq $line -or $line -notmatch $Pattern) {
        throw "Unexpected client line while waiting for $Pattern`: $line"
    }
    return $line
}

function Complete-Client {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Label,
        [int]$TimeoutMs = 5000
    )
    if (-not $Process.WaitForExit($TimeoutMs)) {
        Stop-ProcessTree $Process
        throw "$Label did not exit"
    }
    $stdout = $Process.StandardOutput.ReadToEnd().Trim()
    $stderr = $Process.StandardError.ReadToEnd().Trim()
    $exitCode = $Process.ExitCode
    $Process.Dispose()
    if ($exitCode -ne 0) {
        throw "$Label failed exit=$exitCode $stdout $stderr"
    }
    return ($stdout + "`n" + $stderr).Trim()
}

function Wait-ServerLine {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Pattern,
        [int]$TimeoutMs = 5000
    )
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ($true) {
        $remaining = [int]($deadline - [DateTime]::UtcNow).TotalMilliseconds
        if ($remaining -le 0) { throw "Timed out waiting for server line $Pattern" }
        $task = $Process.StandardOutput.ReadLineAsync()
        if (-not $task.Wait($remaining)) { throw "Timed out waiting for server line $Pattern" }
        $line = $task.Result
        if ($null -eq $line) { throw "Server stdout closed waiting for $Pattern" }
        if ($line -match $Pattern) { return $line }
        if (-not [string]::IsNullOrWhiteSpace($line)) { throw "Unexpected server line: $line" }
    }
}

function Get-Metric {
    param([string]$Text, [string]$Name)
    if ($Text -notmatch ("(?:^|\s)" + [regex]::Escape($Name) + "=([0-9.]+)")) {
        throw "Missing metric $Name in $Text"
    }
    return [double]$Matches[1]
}

$eventProcess = $null
$baselineProcess = $null
$backgroundClients = @()
try {
    $baselineProcess = Start-BaselineServer -Port 18083

    for ($trial = 1; $trial -le 3; $trial++) {
        $eventProcess = Start-EventServer -Port 18090 -ServerArgs @(
            '--capacity', '64',
            '--request-timeout', '5000',
            '--response-timeout', '5000',
            '--poll-interval', '5',
            '--max-requests', '32',
            '--max-runtime', '15000'
        )
        $result = Invoke-Client @('multi', '18090', '32', '/fast', '10000')
        Write-Output "EVENT_MULTI_TRIAL=$trial $result"
        if (-not $eventProcess.WaitForExit(5000)) {
            throw 'Event benchmark server did not exit after max-requests'
        }
        Stop-ProcessTree $eventProcess
        $eventProcess = $null

        $result = Invoke-Client @('multi', '18083', '32', '/ok', '10000')
        Write-Output "SYNC_MULTI_TRIAL=$trial $result"
    }

    $eventProcess = Start-EventServer -Port 18091 -ServerArgs @(
        '--capacity', '8',
        '--request-timeout', '500',
        '--response-timeout', '1000',
        '--poll-interval', '5',
        '--max-runtime', '1000'
    )
    $partial = Start-Client @('hold-until-close', '18091', '1500', '1')
    $backgroundClients += $partial
    [void](Wait-ClientLine $partial '^HOLD_ACTIVE$' 3000)
    $fastResult = Invoke-Client @('request', '18091', '/fast')
    $eventPartialMs = Get-Metric $fastResult 'elapsed_ms'
    [void](Complete-Client $partial 'event partial hold client' 5000)
    if (-not $eventProcess.WaitForExit(5000)) { throw 'Event partial server did not exit' }
    $eventPartialSummary = $eventProcess.StandardOutput.ReadToEnd()
    if ($eventPartialSummary -notmatch 'request_deadline_closes=1') {
        throw "Event partial concurrency summary mismatch: $eventPartialSummary"
    }
    Write-Output ("EVENT_PARTIAL_FAST_MS={0:F3}" -f $eventPartialMs)
    Stop-ProcessTree $eventProcess
    $eventProcess = $null

    $partial = Start-Client @('hold-until-close', '18083', '1500', '1')
    $backgroundClients += $partial
    [void](Wait-ClientLine $partial '^HOLD_ACTIVE$' 3000)
    $fastResult = Invoke-Client @('request', '18083', '/ok')
    $syncPartialMs = Get-Metric $fastResult 'elapsed_ms'
    [void](Complete-Client $partial 'sync partial hold client' 5000)
    Write-Output ("SYNC_PARTIAL_FAST_MS={0:F3}" -f $syncPartialMs)

    $eventProcess = Start-EventServer -Port 18092 -ServerArgs @(
        '--capacity', '8',
        '--request-timeout', '5000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--slow-ms', '300',
        '--max-requests', '2',
        '--max-runtime', '10000'
    )
    $slowClient = Start-Client @('request', '18092', '/slow')
    $backgroundClients += $slowClient
    [void](Wait-ServerLine $eventProcess '^SLOW_HANDLER_START$' 5000)
    $fastDuringSlow = Invoke-Client @('request', '18092', '/fast')
    $fastDuringSlowMs = Get-Metric $fastDuringSlow 'elapsed_ms'
    $slowOutput = Complete-Client $slowClient 'slow handler client' 5000
    $slowElapsedMs = Get-Metric $slowOutput 'elapsed_ms'
    if (-not $eventProcess.WaitForExit(5000)) { throw 'Event slow handler server did not exit' }
    Write-Output ("EVENT_SLOW_BLOCKING_FAST_MS={0:F3} SLOW_MS={1:F3}" -f $fastDuringSlowMs, $slowElapsedMs)
    Stop-ProcessTree $eventProcess
    $eventProcess = $null

    $cyclesResult = $null
    $eventProcess = Start-EventServer -Port 18093 -ServerArgs @(
        '--capacity', '16',
        '--request-timeout', '5000',
        '--response-timeout', '5000',
        '--poll-interval', '5',
        '--max-requests', '200',
        '--max-runtime', '15000'
    )
    $cyclesResult = Invoke-Client @('cycles', '18093', '200', '/fast') 20000
    Write-Output "EVENT_CYCLES_200 $cyclesResult"
    if (-not $eventProcess.WaitForExit(5000)) { throw 'Event cycles server did not exit' }
    Stop-ProcessTree $eventProcess
    $eventProcess = $null

    $cyclesResult = Invoke-Client @('cycles', '18083', '200', '/ok') 20000
    Write-Output "SYNC_CYCLES_200 $cyclesResult"
} finally {
    foreach ($client in $backgroundClients) {
        Stop-ProcessTree $client
    }
    Stop-ProcessTree $eventProcess
    Stop-ProcessTree $baselineProcess
}
