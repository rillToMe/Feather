function Resolve-FeatherGooseCompiler {
    param([string]$ExplicitPath)
    $candidate = $ExplicitPath
    if (-not $candidate) {
        $candidate = $env:FEATHER_GOOSE
    }
    if ($candidate) {
        $looksLikePath = [System.IO.Path]::IsPathRooted($candidate) -or $candidate.Contains('\') -or $candidate.Contains('/')
        if ($looksLikePath) {
            $full = Resolve-FeatherCliPath -Path $candidate
            if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
                throw [System.Exception]::new("Goose compiler not found at '$candidate'. Pass --goose <path> or set FEATHER_GOOSE.")
            }
            return $full
        }
        $command = Get-Command $candidate -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $command) {
            throw [System.Exception]::new("Goose compiler '$candidate' was not found on PATH. Pass --goose <path> or set FEATHER_GOOSE.")
        }
        return $command.Source
    }
    $command = Get-Command 'goose' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $command) {
        throw [System.Exception]::new('Goose compiler not found on PATH. Pass --goose <path>, set FEATHER_GOOSE, or add goose to PATH.')
    }
    return $command.Source
}

function Invoke-FeatherGooseProcess {
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Arguments,
        [Parameter(Mandatory)][string]$WorkingDirectory
    )
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Executable
    foreach ($argument in $Arguments) {
        $psi.ArgumentList.Add($argument)
    }
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $psi
    try {
        [void]$process.Start()
    } catch {
        throw [System.Exception]::new("failed to start Goose compiler '$Executable': $($_.Exception.Message)")
    }
    try {
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        $gooseResult = [pscustomobject]@{ ExitCode = $process.ExitCode; StdOut = $stdout; StdErr = $stderr }
        return $gooseResult
    } finally {
        $process.Dispose()
    }
}

$script:FeatherRequiredGooseVersion = '2026.6'

function ConvertFrom-FeatherGooseVersionOutput {
    param([AllowEmptyString()][string]$Text = '')
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $match = [regex]::Match($Text, '(?im)^\s*goose\s+v?(\d{4}\.\d+(?:\.\d+)?)\b')
    if (-not $match.Success) { return $null }
    return $match.Groups[1].Value
}

function Get-FeatherGooseVersionInfo {
    param([Parameter(Mandatory)][string]$GoosePath)
    $workingDirectory = (Get-Location).ProviderPath
    $result = $null
    try {
        $result = Invoke-FeatherGooseProcess -Executable $GoosePath -Arguments @('version') -WorkingDirectory $workingDirectory
    } catch {
        throw [System.Exception]::new("could not run Goose compiler version check for '$GoosePath': $($_.Exception.Message)")
    }
    $combined = ($result.StdOut + "`n" + $result.StdErr)
    if ($result.ExitCode -ne 0) {
        throw [System.Exception]::new("could not determine Goose compiler version from '$GoosePath' (goose version exited with code $($result.ExitCode)). Feather requires Goose v$script:FeatherRequiredGooseVersion.")
    }
    $version = ConvertFrom-FeatherGooseVersionOutput -Text $combined
    if (-not $version) {
        throw [System.Exception]::new("could not determine Goose compiler version from '$GoosePath'. Feather requires Goose v$script:FeatherRequiredGooseVersion.")
    }
    return [pscustomobject]@{
        Version = $version
        RawOutput = $combined.Trim()
    }
}

function Assert-FeatherGooseVersionSupported {
    param([Parameter(Mandatory)][string]$GoosePath)
    $info = Get-FeatherGooseVersionInfo -GoosePath $GoosePath
    if ($info.Version -cne $script:FeatherRequiredGooseVersion) {
        throw [System.Exception]::new("unsupported Goose compiler version 'v$($info.Version)' from '$GoosePath'; Feather is verified only with Goose v$script:FeatherRequiredGooseVersion. Install Goose v$script:FeatherRequiredGooseVersion or select it with --goose, FEATHER_GOOSE, or PATH.")
    }
    return $info
}

function Write-FeatherCapturedOutput {
    param([Parameter(Mandatory)][object]$Result)
    if ($Result.StdOut) {
        [Console]::Out.Write($Result.StdOut)
        [Console]::Out.Flush()
    }
    if ($Result.StdErr) {
        [Console]::Error.Write($Result.StdErr)
        [Console]::Error.Flush()
    }
}

function Invoke-FeatherApplicationProcess {
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Arguments,
        [Parameter(Mandatory)][string]$WorkingDirectory
    )
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Executable
    foreach ($argument in $Arguments) {
        $psi.ArgumentList.Add($argument)
    }
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $false
    $psi.RedirectStandardError = $false
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $psi
    try {
        [void]$process.Start()
    } catch {
        throw [System.Exception]::new("failed to start application '$Executable': $($_.Exception.Message)")
    }
    try {
        $process.WaitForExit()
        return $process.ExitCode
    } finally {
        if (-not $process.HasExited) {
            try { $process.Kill($true) } catch { }
        }
        $process.Dispose()
    }
}
