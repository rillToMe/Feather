$ErrorActionPreference = 'Stop'
$server = Join-Path (Split-Path $PSScriptRoot -Parent) 'examples\rest_api.exe'
$process = Start-Process -FilePath $server -ArgumentList '18082' -PassThru -WindowStyle Hidden

try {
    Start-Sleep -Milliseconds 500
    if ($process.HasExited) {
        throw "REST API server exited with code $($process.ExitCode)"
    }

    $homeResponse = (curl.exe -sS -i 'http://127.0.0.1:18082/' | Out-String)
    if ($homeResponse -notmatch 'HTTP/1\.1 200 OK' -or $homeResponse -notmatch 'X-Feather-Middleware: rest-api' -or $homeResponse -notmatch 'feather-rest-api') {
        throw 'GET / check failed'
    }

    $filtered = (curl.exe -sS 'http://127.0.0.1:18082/users?name=Alice+Smith' | Out-String)
    if ($filtered -notmatch 'Alice Smith' -or $filtered -match 'Bob Jones') {
        throw "GET /users query filter check failed: $filtered"
    }

    $user = (curl.exe -sS 'http://127.0.0.1:18082/users/1' | Out-String)
    if ($user -notmatch '"id":1' -or $user -notmatch 'Alice Smith' -or $user -notmatch 'alice@example.com') {
        throw "GET /users/:id check failed: $user"
    }

    $created = (curl.exe -sS -i -X POST -H 'Content-Type: application/x-www-form-urlencoded' --data 'name=Carol+Lee&email=carol%40example.com' 'http://127.0.0.1:18082/users' | Out-String)
    if ($created -notmatch 'HTTP/1\.1 201 Created' -or $created -notmatch 'Location: /users/3' -or $created -notmatch 'Carol Lee') {
        throw 'POST /users check failed'
    }

    $updated = (curl.exe -sS -i -X PUT --data 'name=Carol+King&email=carol.king%40example.com' 'http://127.0.0.1:18082/users/3' | Out-String)
    if ($updated -notmatch 'HTTP/1\.1 200 OK' -or $updated -notmatch 'Carol King' -or $updated -notmatch 'carol.king@example.com') {
        throw 'PUT /users/:id check failed'
    }

    $deleted = (curl.exe -sS -i -X DELETE 'http://127.0.0.1:18082/users/3' | Out-String)
    if ($deleted -notmatch 'HTTP/1\.1 204 No Content' -or $deleted -match 'Content-Type:') {
        throw 'DELETE /users/:id check failed'
    }

    $gone = (curl.exe -sS -i 'http://127.0.0.1:18082/users/3' | Out-String)
    if ($gone -notmatch 'HTTP/1\.1 404 Not Found' -or $gone -notmatch 'user not found') {
        throw 'Deleted user lookup check failed'
    }

    $bad_query = (curl.exe -sS -i 'http://127.0.0.1:18082/users?name=%GG' | Out-String)
    if ($bad_query -notmatch 'HTTP/1\.1 400 Bad Request' -or $bad_query -notmatch 'invalid query') {
        throw 'Malformed query check failed'
    }

    $missing = (curl.exe -sS -i 'http://127.0.0.1:18082/missing' | Out-String)
    if ($missing -notmatch 'HTTP/1\.1 404 Not Found' -or $missing -notmatch 'X-Feather-Middleware: rest-api') {
        throw 'Framework 404 middleware check failed'
    }

    $method_not_allowed = (curl.exe -sS -i -X PATCH 'http://127.0.0.1:18082/users' | Out-String)
    if ($method_not_allowed -notmatch 'HTTP/1\.1 405 Method Not Allowed' -or $method_not_allowed -notmatch 'Allow: GET, HEAD, POST, OPTIONS' -or $method_not_allowed -notmatch 'X-Feather-Middleware: rest-api') {
        throw 'Framework 405 middleware check failed'
    }

    $automatic_options = (curl.exe -sS -i -X OPTIONS 'http://127.0.0.1:18082/users' | Out-String)
    if ($automatic_options -notmatch 'HTTP/1\.1 204 No Content' -or $automatic_options -notmatch 'Allow: GET, HEAD, POST, OPTIONS') {
        throw 'Automatic OPTIONS check failed'
    }

    Write-Output 'All REST API curl integration checks passed'
} finally {
    if (!$process.HasExited) { Stop-Process -Id $process.Id -Force }
}
