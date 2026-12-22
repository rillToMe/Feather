$ErrorActionPreference = 'Stop'

$sourcePath = Join-Path $PSScriptRoot 'transport_backend_probe.c'
$exePath = Join-Path $PSScriptRoot 'transport_backend_probe.exe'
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
if (-not (Test-Path -LiteralPath $cc)) {
    throw "Missing C compiler: $cc"
}
& $cc -std=c11 -O2 -Wall -Wextra -Werror $sourcePath -lws2_32 -o $exePath
if ($LASTEXITCODE -ne 0) {
    throw "Transport backend probe compile failed: $LASTEXITCODE"
}
& $exePath
if ($LASTEXITCODE -ne 0) {
    throw "Transport backend probe failed: $LASTEXITCODE"
}
Remove-Item -LiteralPath $exePath -Force
