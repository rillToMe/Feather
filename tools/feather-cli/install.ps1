param(
    [string]$Destination = (Join-Path $env:LOCALAPPDATA 'Feather'),
    [switch]$AddToUserPath
)
$ErrorActionPreference = 'Stop'

$sourceTools = Split-Path $PSScriptRoot -Parent
$destinationRoot = [System.IO.Path]::GetFullPath($Destination)
$destinationTools = Join-Path $destinationRoot 'tools'
$binDirectory = Join-Path $destinationRoot 'bin'

$installLayout = @{
    'feather-cli' = @('feather.ps1', 'feather.cmd', 'src')
    'feather-generator' = @('src')
}

foreach ($name in $installLayout.Keys) {
    $sourcePath = Join-Path $sourceTools $name
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Container)) {
        throw "Feather tool directory not found: $sourcePath"
    }
    foreach ($item in $installLayout[$name]) {
        if (-not (Test-Path -LiteralPath (Join-Path $sourcePath $item))) {
            throw "Feather tool file not found: $(Join-Path $sourcePath $item)"
        }
    }
}

$sourceToolsFull = [System.IO.Path]::GetFullPath($sourceTools).TrimEnd('\', '/')
$destinationTrimmed = $destinationRoot.TrimEnd('\', '/')
$separator = [System.IO.Path]::DirectorySeparatorChar
if ($destinationTrimmed -ieq $sourceToolsFull -or
    $destinationTrimmed.StartsWith($sourceToolsFull + $separator, [System.StringComparison]::OrdinalIgnoreCase) -or
    $destinationTrimmed.StartsWith($sourceToolsFull + '/', [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "install destination must be outside the repository tools directory: $destinationRoot"
}

[void][System.IO.Directory]::CreateDirectory($destinationTools)
[void][System.IO.Directory]::CreateDirectory($binDirectory)

foreach ($name in $installLayout.Keys) {
    $sourcePath = Join-Path $sourceTools $name
    $targetPath = Join-Path $destinationTools $name
    if (Test-Path -LiteralPath $targetPath) {
        Remove-Item -LiteralPath $targetPath -Recurse -Force
    }
    [void][System.IO.Directory]::CreateDirectory($targetPath)
    foreach ($item in $installLayout[$name]) {
        Copy-Item -LiteralPath (Join-Path $sourcePath $item) -Destination (Join-Path $targetPath $item) -Recurse -Force
    }
}

$shim = @'
@echo off
setlocal
pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\tools\feather-cli\feather.ps1" %*
exit /b %ERRORLEVEL%
'@
$shimPath = Join-Path $binDirectory 'feather.cmd'
[System.IO.File]::WriteAllText($shimPath, $shim, [System.Text.UTF8Encoding]::new($false))

if ($AddToUserPath) {
    $currentUserPath = [System.Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not $currentUserPath) { $currentUserPath = '' }
    $entries = @($currentUserPath.Split(';') | Where-Object { $_ -ne '' })
    if ($entries -notcontains $binDirectory) {
        $newPath = if ($currentUserPath) { $currentUserPath.TrimEnd(';') + ';' + $binDirectory } else { $binDirectory }
        [System.Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
        Write-Output "Added $binDirectory to the user PATH. Open a new terminal to use it."
    } else {
        Write-Output "$binDirectory is already on the user PATH."
    }
}

Write-Output 'Feather CLI installed.'
Write-Output "Tools: $destinationTools"
Write-Output "Launcher: $shimPath"
if (-not $AddToUserPath) {
    Write-Output "Add '$binDirectory' to PATH, or rerun with -AddToUserPath."
}
