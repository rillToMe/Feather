$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'src\FeatherCli.psm1') -Force

$toolArguments = @($args)
$exitCode = Invoke-FeatherCliMain -Arguments $toolArguments
exit $exitCode
