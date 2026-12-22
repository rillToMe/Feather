function Resolve-FeatherCliPath {
    param([Parameter(Mandatory)][string]$Path)
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return [System.IO.Path]::GetFullPath($Path)
    }
    return [System.IO.Path]::GetFullPath([System.IO.Path]::Combine((Get-Location).ProviderPath, $Path))
}

function Remove-FeatherPathSafe {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Paths
    )
    $errors = [System.Collections.Generic.List[string]]::new()
    foreach ($path in $Paths) {
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        if (-not (Test-Path -LiteralPath $path)) { continue }
        try {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
        } catch {
            $errors.Add("$path`: $($_.Exception.Message)")
        }
    }
    return $errors.ToArray()
}

function Remove-FeatherStaging {
    param(
        [Parameter(Mandatory)][object]$Staging,
        [AllowEmptyCollection()][string[]]$AdditionalPaths = @()
    )
    $errors = [System.Collections.Generic.List[string]]::new()
    if ($Staging.Mode -eq 'workspace' -and $Staging.WorkspaceDir) {
        $workspace = $Staging.WorkspaceDir
        $ownerPath = Join-Path $workspace $script:FeatherOwnerFileName
        $errors.AddRange([string[]]@(Remove-FeatherOwnedWorkspaceContents -Directory $workspace))
        if ($errors.Count -eq 0) {
            if (Test-Path -LiteralPath $ownerPath -PathType Leaf) {
                try { Remove-Item -LiteralPath $ownerPath -Force -ErrorAction Stop } catch { $errors.Add("$ownerPath`: $($_.Exception.Message)") }
            }
            if ($errors.Count -eq 0 -and (Test-Path -LiteralPath $workspace -PathType Container)) {
                $remaining = @(Get-ChildItem -LiteralPath $workspace -Force -ErrorAction SilentlyContinue)
                if ($remaining.Count -eq 0) {
                    try { Remove-Item -LiteralPath $workspace -Force -ErrorAction Stop } catch { $errors.Add("$workspace`: $($_.Exception.Message)") }
                }
            }
        }
    } elseif ($Staging.Mode -eq 'same-dir') {
        $ownerPath = $null
        foreach ($path in @($Staging.CleanupPaths)) {
            if (-not $path) { continue }
            if ($path -match '\.feathercli-[0-9a-fA-F]{32}\.owner\.json$') {
                $ownerPath = $path
                continue
            }
            if (-not (Test-Path -LiteralPath $path)) { continue }
            if (Test-Path -LiteralPath $path -PathType Container) {
                if (-not (Remove-FeatherDirectoryIfStillOwned -Path $path)) { $errors.Add("failed to remove generated directory: $path") }
            } else {
                if (-not (Remove-FeatherFileIfStillOwned -Path $path)) { $errors.Add("failed to remove generated file: $path") }
            }
        }
        if ($errors.Count -eq 0 -and $ownerPath -and (Test-Path -LiteralPath $ownerPath -PathType Leaf)) {
            if (-not (Remove-FeatherFileIfStillOwned -Path $ownerPath)) { $errors.Add("failed to remove staging owner metadata: $ownerPath") }
        }
    } else {
        $errors.AddRange([string[]]@(Remove-FeatherPathSafe -Paths @($Staging.CleanupPaths)))
    }
    if ($AdditionalPaths.Count -gt 0) {
        $errors.AddRange([string[]]@(Remove-FeatherPathSafe -Paths $AdditionalPaths))
    }
    return $errors.ToArray()
}

$script:FeatherOwnerFileName = '.feather-cli-owner.json'

function Remove-FeatherOwnedWorkspaceContents {
    param([Parameter(Mandatory)][string]$Directory)
    $errors = [System.Collections.Generic.List[string]]::new()
    $entries = @(Get-ChildItem -LiteralPath $Directory -Force -ErrorAction SilentlyContinue)
    foreach ($entry in $entries) {
        if ($entry.Name -eq $script:FeatherOwnerFileName) { continue }
        if ($entry.PSIsContainer) {
            if ($entry.Name.EndsWith('_generated', [System.StringComparison]::OrdinalIgnoreCase)) {
                if (-not (Remove-FeatherDirectoryIfStillOwned -Path $entry.FullName)) {
                    $errors.Add("failed to remove generated directory: $($entry.FullName)")
                }
            }
        } elseif ($entry.Name.EndsWith('.generated.goose', [System.StringComparison]::OrdinalIgnoreCase) -or
                  $entry.Name.EndsWith('.generated.build', [System.StringComparison]::OrdinalIgnoreCase)) {
            if (-not (Remove-FeatherFileIfStillOwned -Path $entry.FullName)) {
                $errors.Add("failed to remove generated file: $($entry.FullName)")
            }
        }
    }
    return $errors.ToArray()
}

function Remove-FeatherRunDirectory {
    param([Parameter(Mandatory)][string]$Directory)
    $errors = [System.Collections.Generic.List[string]]::new()
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { return $errors.ToArray() }
    $ownerPath = Join-Path $Directory $script:FeatherOwnerFileName
    $exePath = Join-Path $Directory 'app.exe'
    if (Test-Path -LiteralPath $exePath -PathType Leaf) {
        if (-not (Remove-FeatherFileIfStillOwned -Path $exePath)) {
            $errors.Add("failed to remove temporary executable: $exePath")
        }
    }
    if ($errors.Count -eq 0 -and (Test-Path -LiteralPath $ownerPath -PathType Leaf)) {
        if (-not (Remove-FeatherFileIfStillOwned -Path $ownerPath)) {
            $errors.Add("failed to remove staging owner metadata: $ownerPath")
        }
    }
    if ($errors.Count -eq 0) {
        $remaining = @(Get-ChildItem -LiteralPath $Directory -Force -ErrorAction SilentlyContinue)
        if ($remaining.Count -eq 0) {
            try { Remove-Item -LiteralPath $Directory -Force -ErrorAction Stop } catch { $errors.Add("$Directory`: $($_.Exception.Message)") }
        }
    }
    return $errors.ToArray()
}

function Get-FeatherProcessIdentity {
    $process = [System.Diagnostics.Process]::GetCurrentProcess()
    return [pscustomobject]@{
        Pid = $process.Id
        StartTicks = $process.StartTime.ToUniversalTime().Ticks
    }
}

function Test-FeatherProcessIdentityActive {
    param(
        [Parameter(Mandatory)][int]$ProcessId,
        [Parameter(Mandatory)][long]$StartTicks
    )
    try {
        $process = [System.Diagnostics.Process]::GetProcessById($ProcessId)
        if ($process.HasExited) { return $false }
        return ($process.StartTime.ToUniversalTime().Ticks -eq $StartTicks)
    } catch {
        return $false
    }
}

function Write-FeatherOwnerMetadata {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Mode,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$InputFull,
        [Parameter(Mandatory)][string]$InputDir,
        [Parameter(Mandatory)][string]$Stem
    )
    $identity = Get-FeatherProcessIdentity
    $data = [ordered]@{
        schema = 1
        mode = $Mode
        token = $Token
        pid = $identity.Pid
        processStartUtcTicks = $identity.StartTicks
        inputPath = $InputFull
        inputDir = $InputDir
        stem = $Stem
        createdUtc = [System.DateTime]::UtcNow.ToString('o')
    }
    [System.IO.File]::WriteAllText($Path, ($data | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))
}

function Read-FeatherOwnerMetadata {
    param([Parameter(Mandatory)][string]$Path)
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
        $data = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $data -or $data.schema -ne 1) { return $null }
        $mode = [string]$data.mode
        if (@('workspace', 'same-dir', 'run-temp') -notcontains $mode) { return $null }
        $token = [string]$data.token
        if ($token -notmatch '^[0-9a-fA-F]{32}$') { return $null }
        $ownerPid = 0
        if (-not [int]::TryParse([string]$data.pid, [ref]$ownerPid) -or $ownerPid -le 0) { return $null }
        $startTicks = [long]0
        if (-not [long]::TryParse([string]$data.processStartUtcTicks, [ref]$startTicks) -or $startTicks -le 0) { return $null }
        $inputDir = [string]$data.inputDir
        $stem = [string]$data.stem
        $inputPath = [string]$data.inputPath
        if ([string]::IsNullOrWhiteSpace($inputDir) -or [string]::IsNullOrWhiteSpace($stem) -or [string]::IsNullOrWhiteSpace($inputPath)) { return $null }
        if ([System.IO.Path]::GetFileName($stem) -cne $stem -or $stem -eq '.' -or $stem -eq '..') { return $null }
        return [pscustomobject]@{
            Mode = $mode
            Token = $token.ToLowerInvariant()
            Pid = $ownerPid
            StartTicks = $startTicks
            InputDir = $inputDir
            Stem = $stem
            InputPath = $inputPath
        }
    } catch {
        return $null
    }
}

function Test-FeatherSamePath {
    param([string]$Left, [string]$Right)
    if ([string]::IsNullOrWhiteSpace($Left) -or [string]::IsNullOrWhiteSpace($Right)) { return $false }
    try {
        $leftFull = [System.IO.Path]::GetFullPath($Left).TrimEnd('\', '/')
        $rightFull = [System.IO.Path]::GetFullPath($Right).TrimEnd('\', '/')
        return [string]::Equals($leftFull, $rightFull, [System.StringComparison]::OrdinalIgnoreCase)
    } catch {
        return $false
    }
}

function Get-FeatherGeneratedMarkerState {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $text = [System.IO.File]::ReadAllText($Path)
        if ([regex]::IsMatch($text, '(?m)^// Generated by Feather Generator from .+\. Do not edit\.\r?$')) {
            return 'Match'
        }
        return 'Mismatch'
    } catch {
        return 'Unreadable'
    }
}

function Test-FeatherGeneratedMarker {
    param([Parameter(Mandatory)][string]$Path)
    return ((Get-FeatherGeneratedMarkerState -Path $Path) -eq 'Match')
}

function Remove-FeatherFileIfStillOwned {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($item.PSIsContainer) { return $true }
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
        Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
        return $true
    } catch {
        if (-not (Test-Path -LiteralPath $Path)) { return $true }
        return $false
    }
}

function Remove-FeatherDirectoryIfStillOwned {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (-not $item.PSIsContainer) { return $true }
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        return $true
    } catch {
        if (-not (Test-Path -LiteralPath $Path)) { return $true }
        return $false
    }
}

function Remove-FeatherStaleWorkspaceDirectory {
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$InputDir
    )
    try {
        $item = Get-Item -LiteralPath $Directory -Force -ErrorAction Stop
        if (-not $item.PSIsContainer) { return }
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return }
        $ownerPath = Join-Path $Directory $script:FeatherOwnerFileName
        $owner = Read-FeatherOwnerMetadata -Path $ownerPath
        if ($null -eq $owner) { return }
        if ($owner.Mode -ne 'workspace' -or $owner.Token -cne $Token.ToLowerInvariant()) { return }
        if (-not (Test-FeatherSamePath -Left $owner.InputDir -Right $InputDir)) { return }
        if (Test-FeatherProcessIdentityActive -ProcessId $owner.Pid -StartTicks $owner.StartTicks) { return }

        $failed = $false
        $entries = @(Get-ChildItem -LiteralPath $Directory -Force -ErrorAction SilentlyContinue)
        foreach ($entry in $entries) {
            if ($entry.Name -eq $script:FeatherOwnerFileName) { continue }
            if ($entry.PSIsContainer) {
                if ($entry.Name.EndsWith('_generated', [System.StringComparison]::OrdinalIgnoreCase)) {
                    $dispatcher = Join-Path $entry.FullName 'dispatchers.goose'
                    $state = if (Test-Path -LiteralPath $dispatcher -PathType Leaf) { Get-FeatherGeneratedMarkerState -Path $dispatcher } else { 'Unreadable' }
                    if ($state -eq 'Match') {
                        if (-not (Remove-FeatherDirectoryIfStillOwned -Path $entry.FullName)) { $failed = $true }
                    } elseif ($state -eq 'Unreadable') {
                        $failed = $true
                    }
                }
            } elseif ($entry.Name.EndsWith('.generated.goose', [System.StringComparison]::OrdinalIgnoreCase) -or
                      $entry.Name.EndsWith('.generated.build', [System.StringComparison]::OrdinalIgnoreCase)) {
                $state = Get-FeatherGeneratedMarkerState -Path $entry.FullName
                if ($state -eq 'Match') {
                    if (-not (Remove-FeatherFileIfStillOwned -Path $entry.FullName)) { $failed = $true }
                } elseif ($state -eq 'Unreadable') {
                    $failed = $true
                }
            }
        }
        if (-not $failed) {
            if (-not (Remove-FeatherFileIfStillOwned -Path $ownerPath)) { return }
            $remaining = @(Get-ChildItem -LiteralPath $Directory -Force -ErrorAction SilentlyContinue)
            if ($remaining.Count -eq 0) {
                [void](Remove-FeatherDirectoryIfStillOwned -Path $Directory)
            }
        }
    } catch { }
}

function Remove-FeatherStaleSameDirOwner {
    param(
        [Parameter(Mandatory)][string]$OwnerPath,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$InputDir
    )
    try {
        $owner = Read-FeatherOwnerMetadata -Path $OwnerPath
        if ($null -eq $owner) { return }
        if ($owner.Mode -ne 'same-dir' -or $owner.Token -cne $Token.ToLowerInvariant()) { return }
        if (-not (Test-FeatherSamePath -Left $owner.InputDir -Right $InputDir)) { return }
        $expectedInput = [System.IO.Path]::GetFullPath((Join-Path $InputDir ($owner.Stem + '.goose')))
        if (-not (Test-FeatherSamePath -Left $owner.InputPath -Right $expectedInput)) { return }
        if (Test-FeatherProcessIdentityActive -ProcessId $owner.Pid -StartTicks $owner.StartTicks) { return }

        $failed = $false
        $rootPath = Join-Path $InputDir ($owner.Stem + '.feathercli' + $owner.Token + '.generated.goose')
        $sidecarPath = Join-Path $InputDir ($owner.Stem + '.feathercli' + $owner.Token + '.generated.build')
        foreach ($path in @($rootPath, $sidecarPath)) {
            if (Test-Path -LiteralPath $path -PathType Leaf) {
                $state = Get-FeatherGeneratedMarkerState -Path $path
                if ($state -eq 'Match') {
                    if (-not (Remove-FeatherFileIfStillOwned -Path $path)) { $failed = $true }
                } elseif ($state -eq 'Unreadable') {
                    $failed = $true
                }
            }
        }
        $suffix = 'feathercli' + $owner.Token + '_generated'
        $directories = @(Get-ChildItem -LiteralPath $InputDir -Force -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name.EndsWith($suffix, [System.StringComparison]::OrdinalIgnoreCase) })
        foreach ($directory in $directories) {
            $dispatcher = Join-Path $directory.FullName 'dispatchers.goose'
            $state = if (Test-Path -LiteralPath $dispatcher -PathType Leaf) { Get-FeatherGeneratedMarkerState -Path $dispatcher } else { 'Unreadable' }
            if ($state -eq 'Match') {
                if (-not (Remove-FeatherDirectoryIfStillOwned -Path $directory.FullName)) { $failed = $true }
            } elseif ($state -eq 'Unreadable') {
                $failed = $true
            }
        }
        if (-not $failed) {
            [void](Remove-FeatherFileIfStillOwned -Path $OwnerPath)
        }
    } catch { }
}

function Remove-FeatherStaleRunDirectories {
    $tempRoot = [System.IO.Path]::GetTempPath()
    $directories = @(Get-ChildItem -LiteralPath $tempRoot -Force -Directory -Filter 'feather-cli-*' -ErrorAction SilentlyContinue)
    foreach ($directory in $directories) {
        $match = [regex]::Match($directory.Name, '^feather-cli-([0-9a-fA-F]{32})$')
        if (-not $match.Success) { continue }
        try {
            if ($directory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
            $token = $match.Groups[1].Value.ToLowerInvariant()
            $ownerPath = Join-Path $directory.FullName $script:FeatherOwnerFileName
            $owner = Read-FeatherOwnerMetadata -Path $ownerPath
            if ($null -eq $owner) { continue }
            if ($owner.Mode -ne 'run-temp' -or $owner.Token -cne $token) { continue }
            if (Test-FeatherProcessIdentityActive -ProcessId $owner.Pid -StartTicks $owner.StartTicks) { continue }
            $failed = $false
            $exePath = Join-Path $directory.FullName 'app.exe'
            if (Test-Path -LiteralPath $exePath -PathType Leaf) {
                if (-not (Remove-FeatherFileIfStillOwned -Path $exePath)) { $failed = $true }
            }
            if (-not $failed) {
                if (-not (Remove-FeatherFileIfStillOwned -Path $ownerPath)) { $failed = $true }
            }
            if (-not $failed) {
                $remaining = @(Get-ChildItem -LiteralPath $directory.FullName -Force -ErrorAction SilentlyContinue)
                if ($remaining.Count -eq 0) {
                    [void](Remove-FeatherDirectoryIfStillOwned -Path $directory.FullName)
                }
            }
        } catch { }
    }
}

function Remove-FeatherStaleStaging {
    param([Parameter(Mandatory)][string]$InputDir)
    $inputFull = [System.IO.Path]::GetFullPath($InputDir).TrimEnd('\', '/')
    if (-not (Test-Path -LiteralPath $inputFull -PathType Container)) { return }
    $directories = @(Get-ChildItem -LiteralPath $inputFull -Force -Directory -Filter '.feather-cli-*' -ErrorAction SilentlyContinue)
    foreach ($directory in $directories) {
        $match = [regex]::Match($directory.Name, '^\.feather-cli-([0-9a-fA-F]{32})$')
        if (-not $match.Success) { continue }
        Remove-FeatherStaleWorkspaceDirectory -Directory $directory.FullName -Token $match.Groups[1].Value -InputDir $inputFull
    }
    $ownerFiles = @(Get-ChildItem -LiteralPath $inputFull -Force -File -Filter '.feathercli-*.owner.json' -ErrorAction SilentlyContinue)
    foreach ($ownerFile in $ownerFiles) {
        $match = [regex]::Match($ownerFile.Name, '^\.feathercli-([0-9a-fA-F]{32})\.owner\.json$')
        if (-not $match.Success) { continue }
        Remove-FeatherStaleSameDirOwner -OwnerPath $ownerFile.FullName -Token $match.Groups[1].Value -InputDir $inputFull
    }
    Remove-FeatherStaleRunDirectories
}

function New-FeatherStaging {
    param(
        [Parameter(Mandatory)][string]$InputFull
    )
    $inputDir = Split-Path $InputFull -Parent
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($InputFull)
    Remove-FeatherStaleStaging -InputDir $inputDir

    $token = [System.Guid]::NewGuid().ToString('N')
    $workspace = Join-Path $inputDir ('.feather-cli-' + $token)
    $workspaceRoot = Join-Path $workspace ($stem + '.generated.goose')
    [void][System.IO.Directory]::CreateDirectory($workspace)
    Write-FeatherOwnerMetadata -Path (Join-Path $workspace $script:FeatherOwnerFileName) -Mode 'workspace' -Token $token -InputFull $InputFull -InputDir $inputDir -Stem $stem

    try {
        $result = Invoke-FeatherGenerate -InputPath $InputFull -OutputPath $workspaceRoot
        return [pscustomobject]@{
            Mode = 'workspace'
            WorkspaceDir = $workspace
            GeneratedRoot = $result.OutputPath
            ModulePath = $result.ModulePath
            SidecarPath = $result.SidecarPath
            CleanupPaths = @($workspace)
            GenerateResult = $result
        }
    } catch {
        $message = $_.Exception.Message
        if ($message -notmatch 'cross-directory output is not supported') {
            [void](Remove-FeatherPathSafe -Paths @($workspace))
            throw
        }
        [void](Remove-FeatherPathSafe -Paths @($workspace))
    }

    $ownerPath = Join-Path $inputDir ('.feathercli-' + $token + '.owner.json')
    Write-FeatherOwnerMetadata -Path $ownerPath -Mode 'same-dir' -Token $token -InputFull $InputFull -InputDir $inputDir -Stem $stem
    $stagedRoot = Join-Path $inputDir ($stem + '.feathercli' + $token + '.generated.goose')
    try {
        $result = Invoke-FeatherGenerate -InputPath $InputFull -OutputPath $stagedRoot
    } catch {
        [void](Remove-FeatherPathSafe -Paths @($ownerPath))
        throw
    }
    $cleanupPaths = [System.Collections.Generic.List[string]]::new()
    $cleanupPaths.Add($result.OutputPath)
    $cleanupPaths.Add((Split-Path $result.ModulePath -Parent))
    if ($result.SidecarPath) {
        $cleanupPaths.Add($result.SidecarPath)
    }
    $cleanupPaths.Add($ownerPath)
    return [pscustomobject]@{
        Mode = 'same-dir'
        WorkspaceDir = $null
        GeneratedRoot = $result.OutputPath
        ModulePath = $result.ModulePath
        SidecarPath = $result.SidecarPath
        CleanupPaths = $cleanupPaths.ToArray()
        GenerateResult = $result
    }
}

function Get-FeatherSidecarOutputName {
    param([Parameter(Mandatory)][string]$InputFull)
    $sidecarPath = [System.IO.Path]::ChangeExtension($InputFull, '.build')
    if (-not (Test-Path -LiteralPath $sidecarPath -PathType Leaf)) {
        return $null
    }
    $text = [System.IO.File]::ReadAllText($sidecarPath)
    $match = [regex]::Match($text, '(?m)^\s*output\s*=\s*"((?:[^"\\]|\\.)*)"\s*;?\s*$')
    if (-not $match.Success) {
        return $null
    }
    return $match.Groups[1].Value
}

function Resolve-FeatherBuildOutput {
    param(
        [Parameter(Mandatory)][string]$InputFull,
        [AllowNull()][string]$ExplicitOutput
    )
    $inputDir = Split-Path $InputFull -Parent
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($InputFull)
    if ($ExplicitOutput) {
        $full = Resolve-FeatherCliPath -Path $ExplicitOutput
        if (Test-Path -LiteralPath $full -PathType Container) {
            throw [System.Exception]::new("build output path is a directory: $ExplicitOutput; pass a file path.")
        }
        return [pscustomobject]@{
            Path = $full
            Explicit = $true
            UseSidecarOutput = $false
            ExistsBeforeBuild = (Test-Path -LiteralPath $full -PathType Leaf)
        }
    }
    $sidecarOutput = Get-FeatherSidecarOutputName -InputFull $InputFull
    if ($sidecarOutput) {
        $name = $sidecarOutput
        if ([string]::IsNullOrWhiteSpace([System.IO.Path]::GetExtension($name))) {
            $name += '.exe'
        }
        $full = [System.IO.Path]::GetFullPath((Join-Path $inputDir $name))
        return [pscustomobject]@{
            Path = $full
            Explicit = $false
            UseSidecarOutput = $true
            ExistsBeforeBuild = (Test-Path -LiteralPath $full -PathType Leaf)
        }
    }
    $full = Join-Path $inputDir ($stem + '.exe')
    return [pscustomobject]@{
        Path = $full
        Explicit = $false
        UseSidecarOutput = $false
        ExistsBeforeBuild = (Test-Path -LiteralPath $full -PathType Leaf)
    }
}
