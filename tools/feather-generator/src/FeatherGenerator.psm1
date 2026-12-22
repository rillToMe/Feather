$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Scanner.ps1')
. (Join-Path $PSScriptRoot 'Discovery.ps1')
. (Join-Path $PSScriptRoot 'Generator.ps1')

Export-ModuleMember -Function @(
    'Get-GooseTokens',
    'Get-GooseStringValue',
    'Get-FeatherDiscovery',
    'Invoke-FeatherGenerate',
    'New-FeatherModuleSource',
    'New-FeatherRootSource',
    'Get-FeatherDisplayPath',
    'New-FeatherDiagnosticMessage'
)
