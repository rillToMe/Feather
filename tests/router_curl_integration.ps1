$ErrorActionPreference = 'Stop'
$server = Join-Path $PSScriptRoot 'router_curl_server.exe'
$process = Start-Process -FilePath $server -PassThru -WindowStyle Hidden

try {
    Start-Sleep -Milliseconds 500
    if ($process.HasExited) {
        throw "Router curl server exited with code $($process.ExitCode)"
    }

    $query = (curl.exe -sS -i 'http://127.0.0.1:18081/items/a%20b?q=one+two&flag' | Out-String)
    if ($query -notmatch "`r?`n`r?`na b\|one two\|") { throw 'Query or encoded parameter curl check failed' }

    $static = curl.exe -sS 'http://127.0.0.1:18081/items/static'
    if ($static -ne 'static') { throw "Static precedence curl check failed: $static" }

    $options = (curl.exe -sS -i -X OPTIONS 'http://127.0.0.1:18081/static-only' | Out-String)
    if ($options -notmatch 'HTTP/1\.1 204 No Content' -or $options -notmatch 'Allow: GET, HEAD, OPTIONS') {
        throw 'Automatic OPTIONS curl check failed'
    }

    $missing = (curl.exe -sS -i 'http://127.0.0.1:18081/missing' | Out-String)
    if ($missing -notmatch 'HTTP/1\.1 404 Not Found' -or $missing -match 'X-Before:' -or $missing -notmatch 'X-After: kept') {
        throw '404 middleware response curl check failed'
    }

    $method = (curl.exe -sS -i -X POST 'http://127.0.0.1:18081/static-only' | Out-String)
    if ($method -notmatch 'HTTP/1\.1 405 Method Not Allowed' -or $method -match 'X-Before:' -or $method -notmatch 'X-After: kept') {
        throw '405 middleware response curl check failed'
    }

    Write-Output 'All router curl integration checks passed'
} finally {
    if (!$process.HasExited) { Stop-Process -Id $process.Id -Force }
}
