$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'src\FeatherGenerator.psm1') -Force

function Show-FeatherUsage {
    @'
Feather Generator

Usage:
  feather generate <input.goose> [--out <output.goose|directory>] [--force]
  feather generate --help

The generator writes a transformed root source and a generated dispatcher module.
Compile the generated root with Goose; direct `goose build app.goose` does not run the generator.
'@
}

$arguments = @($args)
if ($arguments.Count -eq 0) {
    [Console]::Error.WriteLine((Show-FeatherUsage))
    exit 1
}
if ($arguments[0] -eq '--help' -or $arguments[0] -eq '-h' -or $arguments[0] -eq 'help') {
    Write-Output (Show-FeatherUsage)
    exit 0
}
if ($arguments[0] -ne 'generate') {
    [Console]::Error.WriteLine("feather: unsupported command '$($arguments[0])'. Only 'feather generate' is available in this milestone.")
    exit 1
}

$inputPath = $null
$outputPath = $null
$force = $false
$index = 1
while ($index -lt $arguments.Count) {
    $arg = $arguments[$index]
    if ($arg -eq '--help' -or $arg -eq '-h') {
        Write-Output (Show-FeatherUsage)
        exit 0
    }
    if ($arg -eq '--force') {
        $force = $true
        $index += 1
        continue
    }
    if ($arg -eq '--out') {
        if ($index + 1 -ge $arguments.Count) {
            [Console]::Error.WriteLine('feather generate: --out requires a path')
            exit 1
        }
        if ($null -ne $outputPath) {
            [Console]::Error.WriteLine('feather generate: --out may be given only once')
            exit 1
        }
        $outputPath = $arguments[$index + 1]
        $index += 2
        continue
    }
    if ($arg.StartsWith('--out=')) {
        if ($null -ne $outputPath) {
            [Console]::Error.WriteLine('feather generate: --out may be given only once')
            exit 1
        }
        $outputPath = $arg.Substring(6)
        $index += 1
        continue
    }
    if ($arg.StartsWith('-')) {
        [Console]::Error.WriteLine("feather generate: unknown option '$arg'")
        exit 1
    }
    if ($null -ne $inputPath) {
        [Console]::Error.WriteLine("feather generate: exactly one input source file is supported; got '$inputPath' and '$arg'")
        exit 1
    }
    $inputPath = $arg
    $index += 1
}

if ($null -eq $inputPath) {
    [Console]::Error.WriteLine('feather generate: input file is required')
    exit 1
}

try {
    $result = Invoke-FeatherGenerate -InputPath $inputPath -OutputPath $outputPath -Force:$force
    Write-Output 'Feather Generator'
    Write-Output '-----------------'
    Write-Output "Input: $(Get-FeatherDisplayPath -FullPath $result.InputPath)"
    Write-Output "Routes discovered: $($result.Routes)"
    Write-Output "Handlers generated: $($result.Handlers)"
    Write-Output "Middleware generated: $($result.Middleware)"
    Write-Output "Generated source: $(Get-FeatherDisplayPath -FullPath $result.OutputPath)"
    Write-Output "Generated module: $(Get-FeatherDisplayPath -FullPath $result.ModulePath)"
    if ($result.SidecarPath) {
        Write-Output "Generated sidecar: $(Get-FeatherDisplayPath -FullPath $result.SidecarPath)"
    }
    Write-Output 'Generation completed successfully.'
    exit 0
} catch {
    Write-Output 'Feather Generator'
    Write-Output '-----------------'
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
