$ErrorActionPreference = 'Stop'

$generatorRoot = $env:FEATHER_GENERATOR_ROOT
if (-not $generatorRoot) {
    $generatorRoot = Join-Path (Split-Path $PSScriptRoot -Parent) '..\feather-generator'
}
$generatorRoot = [System.IO.Path]::GetFullPath($generatorRoot)
$generatorModule = Join-Path $generatorRoot 'src\FeatherGenerator.psm1'
if (-not (Test-Path -LiteralPath $generatorModule -PathType Leaf)) {
    throw "Feather Generator module not found: $generatorModule. Set FEATHER_GENERATOR_ROOT to the feather-generator directory."
}

Import-Module $generatorModule -Global -Force
. (Join-Path $PSScriptRoot 'Arguments.ps1')
. (Join-Path $PSScriptRoot 'Compiler.ps1')
. (Join-Path $PSScriptRoot 'Workspace.ps1')
. (Join-Path $PSScriptRoot 'Commands.ps1')

Export-ModuleMember -Function @(
    'Get-FeatherCliVersion',
    'Get-FeatherCliHelpText',
    'ConvertFrom-FeatherCliArguments',
    'Resolve-FeatherGooseCompiler',
    'Invoke-FeatherGooseProcess',
    'ConvertFrom-FeatherGooseVersionOutput',
    'Get-FeatherGooseVersionInfo',
    'Assert-FeatherGooseVersionSupported',
    'Resolve-FeatherBuildOutput',
    'Get-FeatherSidecarOutputName',
    'New-FeatherStaging',
    'Remove-FeatherStaging',
    'Remove-FeatherStaleStaging',
    'Invoke-FeatherCliMain'
)
