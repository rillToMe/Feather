$ErrorActionPreference = 'Stop'
$examplesDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'examples'

function Start-ExampleServer {
    param([string]$Name, [int]$Port)
    $server = Join-Path $examplesDir $Name
    if (-not (Test-Path -LiteralPath $server -PathType Leaf)) {
        throw "Missing example executable: $server. Build the examples first."
    }
    $process = Start-Process -FilePath $server -ArgumentList $Port -PassThru -WindowStyle Hidden
    $ready = $false
    for ($i = 0; $i -lt 60; $i++) {
        if ($process.HasExited) {
            throw "$Name exited with code $($process.ExitCode)"
        }
        curl.exe -sS --max-time 1 "http://127.0.0.1:$Port/" 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $ready = $true
            break
        }
        Start-Sleep -Milliseconds 100
    }
    if (-not $ready) {
        if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
        throw "$Name did not become ready on port $Port"
    }
    return $process
}

function Stop-ExampleServer {
    param($Process)
    if ($null -ne $Process -and -not $Process.HasExited) {
        Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue
    }
}

$simpleProcess = $null
try {
    $simpleProcess = Start-ExampleServer -Name 'simple_server.exe' -Port 18088
    $homeResponse = (curl.exe -sS -i 'http://127.0.0.1:18088/' | Out-String)
    if ($homeResponse -notmatch 'HTTP/1\.1 200 OK' -or $homeResponse -notmatch "`r?`n`r?`nHello from simple_server!") {
        throw "simple_server GET / failed: $homeResponse"
    }
    $greet = (curl.exe -sS -i 'http://127.0.0.1:18088/hello/Ada%20Lovelace' | Out-String)
    if ($greet -notmatch "`r?`n`r?`nHello, Ada Lovelace!") {
        throw "simple_server GET /hello/:name failed: $greet"
    }
    $echo = (curl.exe -sS -i -X POST --data-binary 'echo-body' 'http://127.0.0.1:18088/echo' | Out-String)
    if ($echo -notmatch 'Content-Type: application/octet-stream' -or $echo -notmatch "`r?`n`r?`necho-body") {
        throw "simple_server POST /echo failed: $echo"
    }
    Write-Output 'PASS simple_server example curl checks'
} finally {
    Stop-ExampleServer $simpleProcess
    $simpleProcess = $null
}

$requestProcess = $null
try {
    $requestProcess = Start-ExampleServer -Name 'request_response.exe' -Port 18089
    $homeResponse = (curl.exe -sS -i 'http://127.0.0.1:18089/' | Out-String)
    if ($homeResponse -notmatch "`r?`n`r?`nrequest_response example") {
        throw "request_response GET / failed: $homeResponse"
    }
    $greet = (curl.exe -sS -i -H 'X-Client: feather' 'http://127.0.0.1:18089/hello/Ada%20Lovelace?title=Dr' | Out-String)
    if ($greet -notmatch "`r?`n`r?`nHello, Dr Ada Lovelace \[feather\]") {
        throw "request_response GET /hello/:name failed: $greet"
    }
    $bad_query = (curl.exe -sS -i 'http://127.0.0.1:18089/hello/Ada?title=%GG' | Out-String)
    if ($bad_query -notmatch 'HTTP/1\.1 400 Bad Request' -or $bad_query -notmatch "`r?`n`r?`ninvalid query") {
        throw "request_response malformed query failed: $bad_query"
    }
    $search = (curl.exe -sS -i 'http://127.0.0.1:18089/search?q=Feather+Query' | Out-String)
    if ($search -notmatch "`r?`n`r?`nFeather Query") {
        throw "request_response GET /search failed: $search"
    }
    $json = (curl.exe -sS -i 'http://127.0.0.1:18089/json' | Out-String)
    if ($json -notmatch 'Content-Type: application/json' -or $json -notmatch '"service":"request_response"') {
        throw "request_response GET /json failed: $json"
    }
    $echo = (curl.exe -sS -i -X POST --data-binary 'request-body' 'http://127.0.0.1:18089/echo' | Out-String)
    if ($echo -notmatch 'Content-Type: application/octet-stream' -or $echo -notmatch "`r?`n`r?`nrequest-body") {
        throw "request_response POST /echo failed: $echo"
    }
    Write-Output 'PASS request_response example curl checks'
} finally {
    Stop-ExampleServer $requestProcess
    $requestProcess = $null
}

$configProcess = $null
try {
    $configProcess = Start-ExampleServer -Name 'server_config.exe' -Port 18090
    $homeResponse = (curl.exe -sS -i 'http://127.0.0.1:18090/' | Out-String)
    if ($homeResponse -notmatch 'HTTP/1\.1 200 OK' -or $homeResponse -notmatch "`r?`n`r?`nServerConfig example") {
        throw "server_config GET / failed: $homeResponse"
    }
    $health = (curl.exe -sS -i 'http://127.0.0.1:18090/health' | Out-String)
    if ($health -notmatch "`r?`n`r?`nok") {
        throw "server_config GET /health failed: $health"
    }
    $longHeader = 'X-Pad: ' + ('a' * 600)
    $tooLarge = (curl.exe -sS -i -H $longHeader 'http://127.0.0.1:18090/' | Out-String)
    if ($tooLarge -notmatch 'HTTP/1\.1 413 Content Too Large') {
        throw "server_config configured max_request_len check failed: $tooLarge"
    }
    Write-Output 'PASS server_config example curl checks'
} finally {
    Stop-ExampleServer $configProcess
    $configProcess = $null
}

Write-Output 'All DX example curl integration checks passed'
