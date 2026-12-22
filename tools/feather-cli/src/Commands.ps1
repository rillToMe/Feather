function Write-FeatherOut {
    param([AllowEmptyString()][string]$Text = '')
    [Console]::Out.WriteLine($Text)
}

function Resolve-FeatherCliInput {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Command
    )
    $full = Resolve-FeatherCliPath -Path $Path
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        throw [System.Exception]::new("feather ${Command}: input file does not exist: $Path")
    }
    if ([System.IO.Path]::GetExtension($full) -ne '.goose') {
        throw [System.Exception]::new("feather ${Command}: input must be a .goose source file: $Path")
    }
    return $full
}

function Invoke-FeatherGenerateCommand {
    param([Parameter(Mandatory)][object]$Config)
    try {
        $result = Invoke-FeatherGenerate -InputPath $Config.Input -OutputPath $Config.OutputPath -Force:$Config.Force
    } catch {
        Write-FeatherOut 'Feather Generator'
        Write-FeatherOut '-----------------'
        [Console]::Error.WriteLine($_.Exception.Message)
        return 1
    }
    Write-FeatherOut 'Feather Generator'
    Write-FeatherOut '-----------------'
    Write-FeatherOut "Input: $(Get-FeatherDisplayPath -FullPath $result.InputPath)"
    Write-FeatherOut "Routes discovered: $($result.Routes)"
    Write-FeatherOut "Handlers generated: $($result.Handlers)"
    Write-FeatherOut "Middleware generated: $($result.Middleware)"
    Write-FeatherOut "Generated source: $(Get-FeatherDisplayPath -FullPath $result.OutputPath)"
    Write-FeatherOut "Generated module: $(Get-FeatherDisplayPath -FullPath $result.ModulePath)"
    if ($result.SidecarPath) {
        Write-FeatherOut "Generated sidecar: $(Get-FeatherDisplayPath -FullPath $result.SidecarPath)"
    }
    Write-FeatherOut 'Generation completed successfully.'
    return 0
}

function Write-FeatherCleanupErrors {
    param([AllowEmptyCollection()][string[]]$Errors)
    foreach ($errorText in @($Errors)) {
        if ($errorText) {
            [Console]::Error.WriteLine("feather CLI: cleanup failed: $errorText")
        }
    }
}

function Invoke-FeatherCheckCommand {
    param([Parameter(Mandatory)][object]$Config)
    try {
        $inputFull = Resolve-FeatherCliInput -Path $Config.Input -Command 'check'
    } catch {
        [Console]::Error.WriteLine($_.Exception.Message)
        return 1
    }
    $displayInput = Get-FeatherDisplayPath -FullPath $inputFull
    try {
        $gooseExe = Resolve-FeatherGooseCompiler -ExplicitPath $Config.GoosePath
        $null = Assert-FeatherGooseVersionSupported -GoosePath $gooseExe
    } catch {
        [Console]::Error.WriteLine("feather check: $($_.Exception.Message)")
        return 1
    }

    Write-FeatherOut 'Feather Check'
    Write-FeatherOut '-------------'
    Write-FeatherOut "Source: $displayInput"

    $stage = $null
    $gooseResult = $null
    $exitCode = 0
    $cleanupErrors = @()
    try {
        try {
            $stage = New-FeatherStaging -InputFull $inputFull
        } catch {
            Write-FeatherOut 'Generator: failed'
            [Console]::Error.WriteLine($_.Exception.Message)
            $exitCode = 1
        }
        if ($exitCode -eq 0) {
            Write-FeatherOut 'Generator: completed'
            $gooseArgs = [System.Collections.Generic.List[string]]::new()
            $gooseArgs.Add('check')
            $gooseArgs.Add($stage.GeneratedRoot)
            foreach ($arg in @($Config.GooseArguments)) { $gooseArgs.Add($arg) }
            foreach ($arg in @($Config.ExtraGooseArguments)) { $gooseArgs.Add($arg) }
            try {
                $gooseResult = Invoke-FeatherGooseProcess -Executable $gooseExe -Arguments $gooseArgs.ToArray() -WorkingDirectory (Split-Path $inputFull -Parent)
            } catch {
                Write-FeatherOut 'Goose compiler: failed to start'
                [Console]::Error.WriteLine("feather check: $($_.Exception.Message)")
                $exitCode = 1
            }
        }
    } finally {
        if ($null -ne $stage) {
            $cleanupErrors = Remove-FeatherStaging -Staging $stage
        }
    }

    if ($null -ne $gooseResult) {
        Write-FeatherCapturedOutput -Result $gooseResult
        if ($gooseResult.ExitCode -ne 0) {
            Write-FeatherOut "Goose compiler: failed (exit code $($gooseResult.ExitCode))"
            if ($exitCode -eq 0) {
                $exitCode = if ($gooseResult.ExitCode -eq 0) { 1 } else { $gooseResult.ExitCode }
            }
        } else {
            Write-FeatherOut 'Goose compiler: completed'
        }
    }
    if ($cleanupErrors.Count -gt 0) {
        Write-FeatherCleanupErrors -Errors $cleanupErrors
        Write-FeatherOut 'Cleanup: failed'
        if ($exitCode -eq 0) { $exitCode = 1 }
    }
    if ($exitCode -eq 0) {
        Write-FeatherOut ''
        Write-FeatherOut 'Check passed.'
    }
    return $exitCode
}

function Invoke-FeatherBuildCommand {
    param([Parameter(Mandatory)][object]$Config)
    try {
        $inputFull = Resolve-FeatherCliInput -Path $Config.Input -Command 'build'
    } catch {
        [Console]::Error.WriteLine($_.Exception.Message)
        return 1
    }
    $displayInput = Get-FeatherDisplayPath -FullPath $inputFull
    try {
        $gooseExe = Resolve-FeatherGooseCompiler -ExplicitPath $Config.GoosePath
        $null = Assert-FeatherGooseVersionSupported -GoosePath $gooseExe
    } catch {
        [Console]::Error.WriteLine("feather build: $($_.Exception.Message)")
        return 1
    }
    try {
        $target = Resolve-FeatherBuildOutput -InputFull $inputFull -ExplicitOutput $Config.OutputPath
    } catch {
        [Console]::Error.WriteLine("feather build: $($_.Exception.Message)")
        return 1
    }
    if ($target.ExistsBeforeBuild -and -not $target.Explicit) {
        [Console]::Error.WriteLine("feather build: output already exists: $(Get-FeatherDisplayPath -FullPath $target.Path)")
        [Console]::Error.WriteLine('  Reason: pass --out <exe> to overwrite an existing executable explicitly, or remove it.')
        return 1
    }

    Write-FeatherOut 'Feather Build'
    Write-FeatherOut '-------------'
    Write-FeatherOut "Source: $displayInput"

    $stage = $null
    $gooseResult = $null
    $exitCode = 0
    $cleanupErrors = @()
    try {
        try {
            $stage = New-FeatherStaging -InputFull $inputFull
        } catch {
            Write-FeatherOut 'Generator: failed'
            [Console]::Error.WriteLine($_.Exception.Message)
            $exitCode = 1
        }
        if ($exitCode -eq 0) {
            Write-FeatherOut 'Generator: completed'
            $gooseArgs = [System.Collections.Generic.List[string]]::new()
            $gooseArgs.Add('build')
            $gooseArgs.Add($stage.GeneratedRoot)
            foreach ($arg in @($Config.GooseArguments)) { $gooseArgs.Add($arg) }
            if (-not $target.UseSidecarOutput) {
                $gooseArgs.Add('-o')
                $gooseArgs.Add($target.Path)
            }
            foreach ($arg in @($Config.ExtraGooseArguments)) { $gooseArgs.Add($arg) }
            try {
                $gooseResult = Invoke-FeatherGooseProcess -Executable $gooseExe -Arguments $gooseArgs.ToArray() -WorkingDirectory (Split-Path $inputFull -Parent)
            } catch {
                Write-FeatherOut 'Goose compiler: failed to start'
                [Console]::Error.WriteLine("feather build: $($_.Exception.Message)")
                $exitCode = 1
            }
        }
    } finally {
        if ($null -ne $stage) {
            $cleanupErrors = Remove-FeatherStaging -Staging $stage
        }
    }

    if ($null -ne $gooseResult) {
        Write-FeatherCapturedOutput -Result $gooseResult
        if ($gooseResult.ExitCode -ne 0) {
            Write-FeatherOut "Goose compiler: failed (exit code $($gooseResult.ExitCode))"
            if ($exitCode -eq 0) {
                $exitCode = if ($gooseResult.ExitCode -eq 0) { 1 } else { $gooseResult.ExitCode }
            }
        } else {
            if (Test-Path -LiteralPath $target.Path -PathType Leaf) {
                Write-FeatherOut 'Goose compiler: completed'
            } else {
                Write-FeatherOut 'Goose compiler: completed'
                [Console]::Error.WriteLine("feather build: Goose finished but expected output was not found: $(Get-FeatherDisplayPath -FullPath $target.Path)")
                $exitCode = 1
            }
        }
    }
    if ($cleanupErrors.Count -gt 0) {
        Write-FeatherCleanupErrors -Errors $cleanupErrors
        Write-FeatherOut 'Cleanup: failed'
        if ($exitCode -eq 0) { $exitCode = 1 }
    }
    if ($exitCode -eq 0) {
        Write-FeatherOut ''
        Write-FeatherOut 'Build successful.'
        Write-FeatherOut "Output: $(Get-FeatherDisplayPath -FullPath $target.Path)"
    } elseif ($null -ne $gooseResult -and $gooseResult.ExitCode -eq 0 -and (Test-Path -LiteralPath $target.Path -PathType Leaf)) {
        Write-FeatherOut "Output: $(Get-FeatherDisplayPath -FullPath $target.Path)"
    }
    return $exitCode
}

function Invoke-FeatherRunCommand {
    param([Parameter(Mandatory)][object]$Config)
    try {
        $inputFull = Resolve-FeatherCliInput -Path $Config.Input -Command 'run'
    } catch {
        [Console]::Error.WriteLine($_.Exception.Message)
        return 1
    }
    try {
        $gooseExe = Resolve-FeatherGooseCompiler -ExplicitPath $Config.GoosePath
        $null = Assert-FeatherGooseVersionSupported -GoosePath $gooseExe
    } catch {
        [Console]::Error.WriteLine("feather run: $($_.Exception.Message)")
        return 1
    }

    $invocationDir = (Get-Location).ProviderPath
    $stage = $null
    $runToken = [System.Guid]::NewGuid().ToString('N')
    $runDir = Join-Path ([System.IO.Path]::GetTempPath()) ('feather-cli-' + $runToken)
    $exePath = Join-Path $runDir 'app.exe'
    $exitCode = 0
    $cleanupErrors = @()
    try {
        try {
            $stage = New-FeatherStaging -InputFull $inputFull
        } catch {
            [Console]::Error.WriteLine("feather run: generator failed: $($_.Exception.Message)")
            $exitCode = 1
        }
        if ($exitCode -eq 0) {
            try {
                [void][System.IO.Directory]::CreateDirectory($runDir)
                $runInputDir = Split-Path $inputFull -Parent
                $runStem = [System.IO.Path]::GetFileNameWithoutExtension($inputFull)
                Write-FeatherOwnerMetadata -Path (Join-Path $runDir $script:FeatherOwnerFileName) -Mode 'run-temp' -Token $runToken -InputFull $inputFull -InputDir $runInputDir -Stem $runStem
            } catch {
                [Console]::Error.WriteLine("feather run: cannot create temporary directory '$runDir': $($_.Exception.Message)")
                $exitCode = 1
            }
        }
        if ($exitCode -eq 0) {
            $gooseArgs = [System.Collections.Generic.List[string]]::new()
            $gooseArgs.Add('build')
            $gooseArgs.Add($stage.GeneratedRoot)
            foreach ($arg in @($Config.GooseArguments)) { $gooseArgs.Add($arg) }
            $gooseArgs.Add('-o')
            $gooseArgs.Add($exePath)
            $gooseResult = $null
            try {
                $gooseResult = Invoke-FeatherGooseProcess -Executable $gooseExe -Arguments $gooseArgs.ToArray() -WorkingDirectory (Split-Path $inputFull -Parent)
            } catch {
                [Console]::Error.WriteLine("feather run: $($_.Exception.Message)")
                $exitCode = 1
            }
            if ($null -ne $gooseResult) {
                if ($gooseResult.StdOut) {
                    [Console]::Error.Write($gooseResult.StdOut)
                    [Console]::Error.Flush()
                }
                if ($gooseResult.StdErr) {
                    [Console]::Error.Write($gooseResult.StdErr)
                    [Console]::Error.Flush()
                }
                if ($gooseResult.ExitCode -ne 0) {
                    [Console]::Error.WriteLine("feather run: Goose compiler failed (exit code $($gooseResult.ExitCode))")
                    $exitCode = if ($gooseResult.ExitCode -eq 0) { 1 } else { $gooseResult.ExitCode }
                } elseif (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) {
                    [Console]::Error.WriteLine("feather run: Goose compiler did not produce an executable: $exePath")
                    $exitCode = 1
                }
            }
        }
        if ($exitCode -eq 0) {
            try {
                $exitCode = Invoke-FeatherApplicationProcess -Executable $exePath -Arguments @($Config.ApplicationArguments) -WorkingDirectory $invocationDir
            } catch {
                [Console]::Error.WriteLine("feather run: $($_.Exception.Message)")
                $exitCode = 1
            }
        }
    } finally {
        $cleanupErrors = @()
        if ($null -ne $stage) {
            $cleanupErrors += @(Remove-FeatherStaging -Staging $stage)
        }
        $cleanupErrors += @(Remove-FeatherRunDirectory -Directory $runDir)
    }

    if ($cleanupErrors.Count -gt 0) {
        Write-FeatherCleanupErrors -Errors $cleanupErrors
        [Console]::Error.WriteLine('feather run: cleanup failed; temporary files may remain.')
        if ($exitCode -eq 0) { $exitCode = 1 }
    }
    return $exitCode
}

function Invoke-FeatherCliMain {
    param(
        [AllowEmptyCollection()][string[]]$Arguments = @()
    )
    try {
        $config = ConvertFrom-FeatherCliArguments -Arguments $Arguments
    } catch [System.ArgumentException] {
        [Console]::Error.WriteLine($_.Exception.Message)
        return 2
    } catch {
        if ($_.Exception -is [System.ArgumentException]) {
            [Console]::Error.WriteLine($_.Exception.Message)
            return 2
        }
        throw
    }
    switch ($config.Action) {
        'Help' {
            Write-FeatherOut (Get-FeatherCliHelpText -Command $config.Command).TrimEnd()
            return 0
        }
        'Version' {
            Write-FeatherOut "feather $(Get-FeatherCliVersion)"
            return 0
        }
        'Command' {
            switch ($config.Command) {
                'generate' { return Invoke-FeatherGenerateCommand -Config $config }
                'check' { return Invoke-FeatherCheckCommand -Config $config }
                'build' { return Invoke-FeatherBuildCommand -Config $config }
                'run' { return Invoke-FeatherRunCommand -Config $config }
            }
        }
    }
    return 1
}
