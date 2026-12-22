$ErrorActionPreference = 'Stop'
$server = Join-Path (Split-Path $PSScriptRoot -Parent) 'examples\facade_server.exe'
$process = Start-Process -FilePath $server -ArgumentList '18084' -PassThru -WindowStyle Hidden

try {
    $ready = $false
    for ($i = 0; $i -lt 50; $i++) {
        if ($process.HasExited) {
            throw "Facade server exited with code $($process.ExitCode)"
        }
        curl.exe -sS --max-time 1 'http://127.0.0.1:18084/' 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $ready = $true
            break
        }
        Start-Sleep -Milliseconds 100
    }
    if (!$ready) {
        throw 'Facade server did not become ready'
    }

    $homeResponse = (curl.exe -sS -i 'http://127.0.0.1:18084/' | Out-String)
    if ($homeResponse -notmatch 'HTTP/1\.1 200 OK' -or $homeResponse -notmatch 'Content-Type: text/plain' -or $homeResponse -notmatch "`r?`n`r?`nHello, World!") {
        throw 'GET / facade check failed'
    }

    $about = (curl.exe -sS -i 'http://127.0.0.1:18084/about' | Out-String)
    if ($about -notmatch 'HTTP/1\.1 200 OK' -or $about -notmatch "`r?`n`r?`nWelcome to Feather!") {
        throw 'GET /about facade check failed'
    }

    $greet = (curl.exe -sS -i -H 'X-Client: feather' 'http://127.0.0.1:18084/hello/Ada%20Lovelace?title=Dr' | Out-String)
    if ($greet -notmatch 'HTTP/1\.1 200 OK' -or $greet -notmatch "`r?`n`r?`nHello, Dr Ada Lovelace \[feather\]") {
        throw "GET /hello/:name facade check failed: $greet"
    }

    $bad_query = (curl.exe -sS -i 'http://127.0.0.1:18084/hello/Ada?title=%GG' | Out-String)
    if ($bad_query -notmatch 'HTTP/1\.1 400 Bad Request' -or $bad_query -notmatch "`r?`n`r?`ninvalid query") {
        throw 'Malformed query facade check failed'
    }

    $echo = (curl.exe -sS -i -X POST -H 'X-Test: yes' --data-binary 'echo-body' 'http://127.0.0.1:18084/echo' | Out-String)
    if ($echo -notmatch 'HTTP/1\.1 200 OK' -or $echo -notmatch 'Content-Type: application/octet-stream' -or $echo -notmatch "`r?`n`r?`necho-body") {
        throw 'POST /echo facade check failed'
    }

    Write-Output 'All facade curl integration checks passed'
} finally {
    if (!$process.HasExited) { Stop-Process -Id $process.Id -Force }
}
