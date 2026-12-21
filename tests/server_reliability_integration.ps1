$ErrorActionPreference = 'Stop'
$port = 18083
$server = Join-Path $PSScriptRoot 'reliability_server.exe'
if (-not (Test-Path -LiteralPath $server)) {
    throw "Missing reliability server executable: $server"
}

$psi = [System.Diagnostics.ProcessStartInfo]::new()
$psi.FileName = $server
$psi.Arguments = "$port"
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true

$process = [System.Diagnostics.Process]::new()
$process.StartInfo = $psi
[void]$process.Start()

function Stop-ServerProcess {
    if ($null -ne $process -and -not $process.HasExited) {
        try { $process.Kill($true) } catch { }
        try { [void]$process.WaitForExit(2000) } catch { }
    }
}

function Read-ResponseUntilClose {
    param(
        [System.IO.Stream]$Stream,
        [int]$TimeoutMs = 3000
    )
    $buffer = [byte[]]::new(1024)
    $Stream.ReadTimeout = $TimeoutMs
    $memory = [System.IO.MemoryStream]::new()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        while ($true) {
            if ($sw.ElapsedMilliseconds -gt $TimeoutMs) {
                throw "Response did not close within $TimeoutMs ms"
            }
            try {
                $n = $Stream.Read($buffer, 0, $buffer.Length)
            } catch {
                throw "Response read failed after $($sw.ElapsedMilliseconds) ms: $($_.Exception.Message)"
            }
            if ($n -eq 0) { break }
            $memory.Write($buffer, 0, $n)
        }
        return [pscustomobject]@{
            Bytes     = $memory.ToArray()
            Text      = [System.Text.Encoding]::ASCII.GetString($memory.ToArray())
            ElapsedMs = $sw.ElapsedMilliseconds
        }
    } finally {
        $memory.Dispose()
    }
}

function Invoke-RawExchange {
    param(
        [string]$Request,
        [int]$TimeoutMs = 3000
    )
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $client.Connect('127.0.0.1', $port)
        $stream = $client.GetStream()
        $stream.WriteTimeout = $TimeoutMs
        $payload = [System.Text.Encoding]::ASCII.GetBytes($Request)
        $stream.Write($payload, 0, $payload.Length)
        $stream.Flush()
        return Read-ResponseUntilClose -Stream $stream -TimeoutMs $TimeoutMs
    } finally {
        $client.Dispose()
    }
}

function Assert-ServerOk {
    if ($process.HasExited) {
        throw "Reliability server exited with code $($process.ExitCode)"
    }
    $body = (& curl.exe -sS --max-time 3 "http://127.0.0.1:$port/ok" | Out-String)
    if ($LASTEXITCODE -ne 0) {
        throw "Server recovery curl failed with exit code $LASTEXITCODE"
    }
    if ($body.Trim() -ne 'ok') {
        throw "Server recovery returned unexpected body: $body"
    }
    if ($process.HasExited) {
        throw "Reliability server exited with code $($process.ExitCode)"
    }
}

function Test-IncompleteSlowClient {
    param(
        [string]$Name,
        [string]$Payload = '',
        [int]$TimeoutMs = 1800
    )
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $client.Connect('127.0.0.1', $port)
        $stream = $client.GetStream()
        $stream.WriteTimeout = 3000
        if ($Payload.Length -gt 0) {
            $bytes = [System.Text.Encoding]::ASCII.GetBytes($Payload)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
        }
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $stream.ReadTimeout = $TimeoutMs
        $buffer = [byte[]]::new(256)
        $received = 0
        while ($true) {
            if ($sw.ElapsedMilliseconds -gt $TimeoutMs) {
                throw "$Name did not close within $TimeoutMs ms"
            }
            try {
                $n = $stream.Read($buffer, 0, $buffer.Length)
            } catch {
                throw "$Name did not close within $TimeoutMs ms: $($_.Exception.Message)"
            }
            if ($n -eq 0) { break }
            $received += $n
        }
        $elapsed = $sw.ElapsedMilliseconds
        if ($received -ne 0) {
            throw "$Name unexpectedly received $received response bytes"
        }
        if ($elapsed -lt 250) {
            throw "$Name closed too early after $elapsed ms"
        }
        if ($elapsed -gt $TimeoutMs) {
            throw "$Name closed too late after $elapsed ms"
        }
    } finally {
        $client.Dispose()
    }
    Assert-ServerOk
}

function Test-SlowTrickle {
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $client.Connect('127.0.0.1', $port)
        $stream = $client.GetStream()
        $stream.WriteTimeout = 4000
        $stream.ReadTimeout = 200
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $stream.WriteByte(0x47)
        $stream.Flush()
        $closed = $false
        $received = 0
        while ($sw.ElapsedMilliseconds -lt 2000) {
            Start-Sleep -Milliseconds 75
            if ($client.Client.Poll(0, [System.Net.Sockets.SelectMode]::SelectRead)) {
                $buffer = [byte[]]::new(16)
                try {
                    $n = $stream.Read($buffer, 0, $buffer.Length)
                } catch {
                    $closed = $true
                    break
                }
                if ($n -eq 0) {
                    $closed = $true
                    break
                }
                $received += $n
                throw "Slow trickle unexpectedly received $n response bytes"
            }
            try {
                $stream.WriteByte(0x58)
                $stream.Flush()
            } catch {
                $closed = $true
                break
            }
        }
        $elapsed = $sw.ElapsedMilliseconds
        if (-not $closed) {
            throw "Slow trickle connection stayed open beyond 2000 ms"
        }
        if ($received -ne 0) {
            throw "Slow trickle received $received response bytes"
        }
        if ($elapsed -lt 250) {
            throw "Slow trickle closed too early after $elapsed ms"
        }
        if ($elapsed -gt 1800) {
            throw "Slow trickle closed too late after $elapsed ms"
        }
    } finally {
        $client.Dispose()
    }
    Assert-ServerOk
}

function Test-ValidTrickle {
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $client.Connect('127.0.0.1', $port)
        $stream = $client.GetStream()
        $stream.WriteTimeout = 2000
        $head = [System.Text.Encoding]::ASCII.GetBytes("GET /ok HTTP/1.1`r`nHost: local")
        $stream.Write($head, 0, $head.Length)
        $stream.Flush()
        Start-Sleep -Milliseconds 100
        $tail = [System.Text.Encoding]::ASCII.GetBytes("host`r`n`r`n")
        $stream.Write($tail, 0, $tail.Length)
        $stream.Flush()
        $result = Read-ResponseUntilClose -Stream $stream -TimeoutMs 1500
        if (-not $result.Text.StartsWith("HTTP/1.1 200 OK`r`n") -or
            -not $result.Text.EndsWith("`r`n`r`nok")) {
            throw "Valid trickle response check failed: $($result.Text)"
        }
    } finally {
        $client.Dispose()
    }
    Assert-ServerOk
}

try {
    $readyTask = $process.StandardOutput.ReadLineAsync()
    if (-not $readyTask.Wait(5000)) {
        throw 'Timed out waiting for reliability server readiness'
    }
    $readyLine = $readyTask.Result
    if ($process.HasExited) {
        throw "Reliability server exited with code $($process.ExitCode)"
    }
    if ($null -eq $readyLine -or $readyLine.Trim() -ne 'RELIABILITY_SERVER_READY') {
        throw "Unexpected reliability server readiness line: $readyLine"
    }
    Assert-ServerOk

    Test-IncompleteSlowClient -Name 'silent client' -Payload ''
    Test-IncompleteSlowClient -Name 'incomplete request line' -Payload 'GET /ok HTTP/1.1'
    Test-IncompleteSlowClient -Name 'incomplete headers' -Payload "GET /ok HTTP/1.1`r`nHost: localhost`r`n"
    Test-IncompleteSlowClient -Name 'incomplete body' -Payload "POST /ok HTTP/1.1`r`nHost: localhost`r`nContent-Length: 5`r`n`r`nhe"
    Test-SlowTrickle
    Test-ValidTrickle

    $disconnectClient = [System.Net.Sockets.TcpClient]::new()
    try {
        $disconnectClient.Connect('127.0.0.1', $port)
        $disconnectStream = $disconnectClient.GetStream()
        $partial = [System.Text.Encoding]::ASCII.GetBytes("GET /ok HTTP/1.1`r`nHost: local")
        $disconnectStream.Write($partial, 0, $partial.Length)
        $disconnectStream.Flush()
    } finally {
        $disconnectClient.Dispose()
    }
    Assert-ServerOk

    $prefix = "GET /ok HTTP/1.1`r`nHost: localhost`r`nX-Pad: "
    $suffix = "`r`n`r`n"
    $exactRequest = $prefix + ('B' * (512 - $prefix.Length - $suffix.Length)) + $suffix
    if ($exactRequest.Length -ne 512) {
        throw 'Exact request construction failed'
    }
    $exactResult = Invoke-RawExchange -Request $exactRequest
    if (-not $exactResult.Text.StartsWith("HTTP/1.1 200 OK`r`n") -or
        -not $exactResult.Text.EndsWith("`r`n`r`nok")) {
        throw "Exact request limit check failed: $($exactResult.Text)"
    }
    Assert-ServerOk

    $manyHeaders = "GET /ok HTTP/1.1`r`nHost: localhost`r`n"
    for ($i = 0; $i -lt 15; $i++) {
        $manyHeaders += "X-Test: value`r`n"
    }
    $manyHeaders += "`r`n"
    if ($manyHeaders.Length -ge 512) {
        throw 'Under-limit header request construction failed'
    }
    $manyHeadersResult = Invoke-RawExchange -Request $manyHeaders
    if (-not $manyHeadersResult.Text.StartsWith("HTTP/1.1 200 OK`r`n") -or
        -not $manyHeadersResult.Text.EndsWith("`r`n`r`nok")) {
        throw "Many-header acceptance check failed: $($manyHeadersResult.Text)"
    }
    Assert-ServerOk

    $tooManyHeaders = "GET /ok HTTP/1.1`r`nHost: localhost`r`n"
    for ($i = 0; $i -lt 64; $i++) {
        $tooManyHeaders += "X-Test: value`r`n"
    }
    $tooManyHeaders += "`r`n"
    if ($tooManyHeaders.Length -le 512) {
        throw 'Over-limit header request construction failed'
    }
    $tooManyResult = Invoke-RawExchange -Request $tooManyHeaders
    if (-not $tooManyResult.Text.StartsWith("HTTP/1.1 413 Content Too Large`r`n")) {
        throw "Header count limit check failed: $($tooManyResult.Text)"
    }
    Assert-ServerOk

    $oversizedRequest = "GET /ok HTTP/1.1`r`nHost: localhost`r`nX-Fill: " + ('A' * 700) + "`r`n`r`n"
    $oversizedResult = Invoke-RawExchange -Request $oversizedRequest
    if (-not $oversizedResult.Text.StartsWith("HTTP/1.1 413 Content Too Large`r`n")) {
        throw "Oversized header request check failed: $($oversizedResult.Text)"
    }
    Assert-ServerOk

    $oversizedBody = Invoke-RawExchange -Request "POST /ok HTTP/1.1`r`nHost: localhost`r`nContent-Length: 8193`r`n`r`n"
    if (-not $oversizedBody.Text.StartsWith("HTTP/1.1 413 Content Too Large`r`n")) {
        throw "Oversized body declaration check failed: $($oversizedBody.Text)"
    }
    Assert-ServerOk

    $malformed = Invoke-RawExchange -Request "GET /ok HTTP/1.1`r`nBroken`r`n`r`n"
    if (-not $malformed.Text.StartsWith("HTTP/1.1 400 Bad Request`r`n") -or
        -not $malformed.Text.EndsWith("`r`n`r`nBad Request")) {
        throw "Malformed request response check failed: $($malformed.Text)"
    }
    Assert-ServerOk

    $exactResponse = Invoke-RawExchange -Request "GET /exact HTTP/1.1`r`nHost: localhost`r`n`r`n"
    if ($exactResponse.Text.Length -ne 200 -or
        -not $exactResponse.Text.StartsWith("HTTP/1.1 200 OK`r`n")) {
        throw "Exact response limit check failed: length=$($exactResponse.Text.Length)"
    }
    Assert-ServerOk

    $bigResponse = Invoke-RawExchange -Request "GET /big HTTP/1.1`r`nHost: localhost`r`n`r`n"
    if ($bigResponse.Bytes.Length -ne 0) {
        throw "Oversized response unexpectedly sent $($bigResponse.Bytes.Length) bytes"
    }
    Assert-ServerOk

    $badHeaderResponse = Invoke-RawExchange -Request "GET /bad HTTP/1.1`r`nHost: localhost`r`n`r`n"
    if ($badHeaderResponse.Bytes.Length -ne 0) {
        throw "Invalid response header unexpectedly sent $($badHeaderResponse.Bytes.Length) bytes"
    }
    Assert-ServerOk

    Write-Output 'All server reliability integration checks passed'
} catch {
    if ($process.HasExited) {
        $serverError = $process.StandardError.ReadToEnd()
        if ($serverError) {
            Write-Output $serverError
        }
    }
    throw
} finally {
    Stop-ServerProcess
}
