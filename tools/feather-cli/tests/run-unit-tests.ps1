$ErrorActionPreference = 'Stop'

$cliRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Import-Module (Join-Path $cliRoot 'src\FeatherCli.psm1') -Force

$script:TestsPassed = 0
$script:TestsFailed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ($Actual -cne $Expected) {
        throw "Assertion failed: $Message`nExpected: $Expected`nActual:   $Actual"
    }
}

function Assert-Match {
    param([string]$Text, [string]$Pattern, [string]$Message)
    if ($Text -notmatch $Pattern) {
        throw "Assertion failed: $Message`nPattern: $Pattern`nText: $Text"
    }
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$Pattern, [string]$Message)
    $threw = $false
    $text = ''
    try {
        & $Action | Out-Null
    } catch {
        $threw = $true
        $text = $_.Exception.Message
    }
    if (-not $threw) { throw "Assertion failed: $Message (no exception was thrown)" }
    if ($Pattern -and $text -notmatch $Pattern) {
        throw "Assertion failed: $Message`nPattern: $Pattern`nActual: $text"
    }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:TestsPassed += 1
        Write-Output "PASS $Name"
    } catch {
        $script:TestsFailed += 1
        Write-Output "FAIL $Name"
        Write-Output "  $($_.Exception.Message)"
    }
}

Invoke-Test 'global help and version parse' {
    $help = ConvertFrom-FeatherCliArguments -Arguments @('--help')
    Assert-Equal $help.Action 'Help' 'global help action'
    Assert-True ($null -eq $help.Command) 'global help has no command'
    $shortHelp = ConvertFrom-FeatherCliArguments -Arguments @('-h')
    Assert-Equal $shortHelp.Action 'Help' 'short help action'
    $version = ConvertFrom-FeatherCliArguments -Arguments @('--version')
    Assert-Equal $version.Action 'Version' 'version action'
    Assert-True ((Get-FeatherCliVersion) -match '^\d+\.\d+\.\d+$') 'version has semantic form'
}

Invoke-Test 'command help parse' {
    foreach ($command in @('generate', 'check', 'build', 'run')) {
        $parsed = ConvertFrom-FeatherCliArguments -Arguments @($command, '--help')
        Assert-Equal $parsed.Action 'Help' "help action for $command"
        Assert-Equal $parsed.Command $command "help command for $command"
        $text = Get-FeatherCliHelpText -Command $command
        Assert-Match $text "feather $command" "help text for $command"
    }
    $helpCommand = ConvertFrom-FeatherCliArguments -Arguments @('help', 'build')
    Assert-Equal $helpCommand.Action 'Help' 'help build action'
    Assert-Equal $helpCommand.Command 'build' 'help build command'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('help', 'nope') } 'unknown command' 'help unknown command rejected'
}

Invoke-Test 'missing and unknown commands and options are rejected' {
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @() } 'command is required' 'missing command'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('frobnicate') } "unknown command 'frobnicate'" 'unknown command'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('--bogus') } "unknown option '--bogus'" 'unknown global option'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('check', 'app.goose', '--bogus') } "unknown option '--bogus'" 'unknown check option'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('build', 'app.goose', '-x') } "unknown option '-x'" 'unknown build option'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('run', 'app.goose', '--out', 'x.exe') } "unknown option '--out'" 'run rejects output option'
}

Invoke-Test 'missing source and multiple inputs are rejected' {
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('generate') } 'input file is required' 'generate missing source'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('check') } 'input file is required' 'check missing source'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('build') } 'input file is required' 'build missing source'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('run') } 'input file is required' 'run missing source'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('check', 'a.goose', 'b.goose') } 'exactly one input source file' 'check multiple inputs'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('build', 'a.goose', 'b.goose') } 'exactly one input source file' 'build multiple inputs'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('run', 'a.goose', 'b.goose') } 'exactly one input source file' 'run multiple inputs'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('generate', 'a.goose', 'b.goose') } 'exactly one input source file' 'generate multiple inputs'
}

Invoke-Test 'generate arguments preserve existing options' {
    $parsed = ConvertFrom-FeatherCliArguments -Arguments @('generate', 'my app.goose', '--out', 'dir with spaces/out.goose', '--force')
    Assert-Equal $parsed.Action 'Command' 'generate action'
    Assert-Equal $parsed.Command 'generate' 'generate command'
    Assert-Equal $parsed.Input 'my app.goose' 'generate input with spaces'
    Assert-Equal $parsed.OutputPath 'dir with spaces/out.goose' 'generate output with spaces'
    Assert-Equal $parsed.Force $true 'generate force flag'
    $equals = ConvertFrom-FeatherCliArguments -Arguments @('generate', 'app.goose', '--out=out.goose')
    Assert-Equal $equals.OutputPath 'out.goose' 'generate --out= value'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('generate', 'app.goose', '--out') } '--out requires a value' 'generate --out missing value'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('generate', 'app.goose', '--unknown') } "unknown option '--unknown'" 'generate unknown option'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('generate', 'app.goose', '--', 'x') } "'--' is not supported" 'generate rejects separator'
}

Invoke-Test 'check arguments parse goose options and separator' {
    $parsed = ConvertFrom-FeatherCliArguments -Arguments @('check', 'my app.goose', '--cc', 'C:\Tool Chain\clang.exe', '--color=never', '--diagnostics', 'json', '-DNAME=1', '-D', 'OTHER=2', '--', '--stats')
    Assert-Equal $parsed.Input 'my app.goose' 'check input'
    Assert-Equal ($parsed.GooseArguments -join '|') '--cc|C:\Tool Chain\clang.exe|--color|never|--diagnostics|json|-DNAME=1|-D|OTHER=2' 'check goose arguments normalized'
    Assert-Equal ($parsed.ExtraGooseArguments -join '|') '--stats' 'check extra goose arguments after separator'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('check', 'app.goose', '-O9') } "unknown option '-O9'" 'invalid optimization option rejected'
}

Invoke-Test 'build arguments parse output compiler and pass-through' {
    $parsed = ConvertFrom-FeatherCliArguments -Arguments @('build', 'app.goose', '-o', 'build/my app.exe', '--cc=C:\Tool Chain\clang.exe', '-O2', '--debug', '--standalone', '--stdlib', 'C:\std lib', '-v')
    Assert-Equal $parsed.OutputPath 'build/my app.exe' 'build output path'
    Assert-Equal ($parsed.GooseArguments -join '|') '--cc|C:\Tool Chain\clang.exe|-O2|--debug|--standalone|--stdlib|C:\std lib|-v' 'build goose options'
    $longOut = ConvertFrom-FeatherCliArguments -Arguments @('build', 'app.goose', '--out=out.exe')
    Assert-Equal $longOut.OutputPath 'out.exe' 'build --out value'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('build', 'app.goose', '-o', 'a.exe', '--out', 'b.exe') } 'output path may be given only once' 'build duplicate output'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('build', 'app.goose', '--cc', 'a', '--cc', 'b') } '--cc may be given only once' 'duplicate cc'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('build', 'app.goose', '--out') } '--out requires a value' 'build missing output value'
}

Invoke-Test 'run arguments preserve application arguments after separator' {
    $parsed = ConvertFrom-FeatherCliArguments -Arguments @('run', 'my app.goose', '--cc', 'C:\Tool Chain\clang.exe', '-O1', '--', '--port', '8080', 'two words', '--help', '-x')
    Assert-Equal $parsed.Input 'my app.goose' 'run input'
    Assert-Equal ($parsed.GooseArguments -join '|') '--cc|C:\Tool Chain\clang.exe|-O1' 'run goose arguments'
    Assert-Equal ($parsed.ApplicationArguments -join '|') '--port|8080|two words|--help|-x' 'run application arguments forwarded verbatim'
    $empty = ConvertFrom-FeatherCliArguments -Arguments @('run', 'app.goose', '--')
    Assert-Equal @($empty.ApplicationArguments).Count 0 'run empty application arguments'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('run', 'app.goose', '--goose', 'a', '--goose', 'b') } '--goose may be given only once' 'duplicate goose override'
    Assert-Throws { ConvertFrom-FeatherCliArguments -Arguments @('run', 'app.goose', '--goose') } '--goose requires a value' 'missing goose override value'
}

Invoke-Test 'goose compiler resolution uses override, env, and PATH' {
    $actual = (Get-Command goose -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    Assert-Equal (Resolve-FeatherGooseCompiler -ExplicitPath $actual) $actual 'explicit absolute goose path resolves'
    Assert-Equal (Resolve-FeatherGooseCompiler -ExplicitPath 'goose') $actual 'explicit bare goose name resolves from PATH'
    Assert-Throws { Resolve-FeatherGooseCompiler -ExplicitPath 'C:\does not exist\goose.exe' } 'Goose compiler not found' 'missing explicit compiler rejected'
    $oldEnv = $env:FEATHER_GOOSE
    try {
        $env:FEATHER_GOOSE = 'C:\does not exist\env goose.exe'
        Assert-Throws { Resolve-FeatherGooseCompiler } 'Goose compiler not found' 'missing FEATHER_GOOSE rejected'
        $env:FEATHER_GOOSE = $actual
        Assert-Equal (Resolve-FeatherGooseCompiler) $actual 'FEATHER_GOOSE override resolves'
    } finally {
        if ($null -eq $oldEnv) { Remove-Item Env:FEATHER_GOOSE -ErrorAction SilentlyContinue } else { $env:FEATHER_GOOSE = $oldEnv }
    }
}

Invoke-Test 'build output resolution preserves sidecar output and explicit paths' {
    $tempRoot = Join-Path $cliRoot ('.unit-tmp-' + [System.Guid]::NewGuid().ToString('N'))
    [void][System.IO.Directory]::CreateDirectory($tempRoot)
    try {
        $sourcePath = Join-Path $tempRoot 'app.goose'
        [System.IO.File]::WriteAllText($sourcePath, "fn main() {}`n", [System.Text.UTF8Encoding]::new($false))
        $default = Resolve-FeatherBuildOutput -InputFull $sourcePath -ExplicitOutput $null
        Assert-Equal $default.Path (Join-Path $tempRoot 'app.exe') 'default output beside source'
        Assert-Equal $default.Explicit $false 'default output is not explicit'
        Assert-Equal $default.UseSidecarOutput $false 'default output does not use sidecar setting'

        [System.IO.File]::WriteAllText((Join-Path $tempRoot 'app.build'), "output = `"named_build`";`n", [System.Text.UTF8Encoding]::new($false))
        $sidecar = Resolve-FeatherBuildOutput -InputFull $sourcePath -ExplicitOutput $null
        Assert-Equal $sidecar.Path (Join-Path $tempRoot 'named_build.exe') 'sidecar output name gets exe extension'
        Assert-Equal $sidecar.UseSidecarOutput $true 'sidecar output preserved'
        Assert-Equal (Get-FeatherSidecarOutputName -InputFull $sourcePath) 'named_build' 'sidecar output name read'

        $explicit = Resolve-FeatherBuildOutput -InputFull $sourcePath -ExplicitOutput (Join-Path $tempRoot 'override.exe')
        Assert-Equal $explicit.Path (Join-Path $tempRoot 'override.exe') 'explicit output path resolves'
        Assert-Equal $explicit.Explicit $true 'explicit output marked explicit'
        Assert-Equal $explicit.UseSidecarOutput $false 'explicit output overrides sidecar'

        Assert-Throws { Resolve-FeatherBuildOutput -InputFull $sourcePath -ExplicitOutput $tempRoot } 'build output path is a directory' 'directory output path rejected'
    } finally {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'staging workspace is unique and removes generated artifacts' {
    $tempRoot = Join-Path $cliRoot ('.unit-tmp-' + [System.Guid]::NewGuid().ToString('N'))
    [void][System.IO.Directory]::CreateDirectory($tempRoot)
    try {
        $sourcePath = Join-Path $tempRoot 'app.goose'
        $featherSrc = (Get-Item (Join-Path $cliRoot '..\..\src')).FullName
        $rel = [System.IO.Path]::GetRelativePath($tempRoot, $featherSrc).Replace('\', '/')
        $source = @"
import feather from "$rel";

fn Home(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("ok");
}

fn main() {
    let app = feather::create();
    app.get("/", Home);
    print("ok\n");
}
"@
        [System.IO.File]::WriteAllText($sourcePath, $source, [System.Text.UTF8Encoding]::new($false))
        $staging = New-FeatherStaging -InputFull $sourcePath
        Assert-True (Test-Path -LiteralPath $staging.GeneratedRoot -PathType Leaf) 'generated root exists during staging'
        Assert-True (Test-Path -LiteralPath $staging.ModulePath -PathType Leaf) 'generated module exists during staging'
        Assert-Equal $staging.Mode 'workspace' 'non-sidecar source uses isolated workspace'
        Assert-True ($staging.WorkspaceDir -like '*\.feather-cli-*') 'workspace is unique hidden directory'
        $errors = @(Remove-FeatherStaging -Staging $staging)
        Assert-Equal $errors.Count 0 'staging cleanup succeeds'
        Assert-True (-not (Test-Path -LiteralPath $staging.GeneratedRoot)) 'generated root removed'
        Assert-True (-not (Test-Path -LiteralPath $staging.WorkspaceDir)) 'workspace directory removed'
        $remaining = @(Get-ChildItem -LiteralPath $tempRoot -Force | Select-Object -ExpandProperty Name)
        Assert-Equal ($remaining -join ',') 'app.goose' 'only original source remains'
    } finally {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test 'goose version parsing detects supported and unsupported versions' {
    Assert-Equal (ConvertFrom-FeatherGooseVersionOutput -Text 'goose v2026.6 (runtime 7dae532b125a)') '2026.6' 'parse supported version'
    Assert-Equal (ConvertFrom-FeatherGooseVersionOutput -Text "noise`n  goose v2026.5 (runtime fake)") '2026.5' 'parse older version'
    Assert-Equal (ConvertFrom-FeatherGooseVersionOutput -Text 'not a version') $null 'unparseable version returns null'
    Assert-Equal (ConvertFrom-FeatherGooseVersionOutput -Text '') $null 'empty version output returns null'
    $actual = (Get-Command goose -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $info = Get-FeatherGooseVersionInfo -GoosePath $actual
    Assert-Equal $info.Version '2026.6' 'actual goose version detected'
    $supported = Assert-FeatherGooseVersionSupported -GoosePath $actual
    Assert-Equal $supported.Version '2026.6' 'supported goose version accepted'
}

Invoke-Test 'stale staging cleanup removes only dead owned staging and preserves active or unrelated files' {
    $tempDir = Join-Path $cliRoot ('.unit-tmp-' + [System.Guid]::NewGuid().ToString('N'))
    [void][System.IO.Directory]::CreateDirectory($tempDir)
    $tempRoot = [System.IO.Path]::GetTempPath()
    $createdRunDirs = [System.Collections.Generic.List[string]]::new()
    $sourcePath = Join-Path $tempDir 'app.goose'
    [System.IO.File]::WriteAllText($sourcePath, "fn main() {}`n", [System.Text.UTF8Encoding]::new($false))
    $marker = '// Generated by Feather Generator from app.goose. Do not edit.' + "`n"
    $deadPid = 2147483647
    $currentProcess = [System.Diagnostics.Process]::GetCurrentProcess()
    $currentTicks = $currentProcess.StartTime.ToUniversalTime().Ticks
    $script:WriteOwner = {
        param([string]$Path, [string]$Mode, [string]$Token, [int]$OwnerPid, [long]$StartTicks, [string]$InputPath, [string]$InputDir, [string]$Stem)
        $data = [ordered]@{
            schema = 1
            mode = $Mode
            token = $Token
            pid = $OwnerPid
            processStartUtcTicks = $StartTicks
            inputPath = $InputPath
            inputDir = $InputDir
            stem = $Stem
            createdUtc = [System.DateTime]::UtcNow.ToString('o')
        }
        [System.IO.File]::WriteAllText($Path, ($data | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))
    }
    try {
        $token1 = [System.Guid]::NewGuid().ToString('N')
        $workspace1 = Join-Path $tempDir ('.feather-cli-' + $token1)
        [void][System.IO.Directory]::CreateDirectory((Join-Path $workspace1 'app_generated'))
        [System.IO.File]::WriteAllText((Join-Path $workspace1 'app.generated.goose'), $marker, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText((Join-Path $workspace1 'app_generated\dispatchers.goose'), $marker, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText((Join-Path $workspace1 'notes.txt'), 'user note', [System.Text.UTF8Encoding]::new($false))
        & $script:WriteOwner (Join-Path $workspace1 '.feather-cli-owner.json') 'workspace' $token1 $deadPid 12345 $sourcePath $tempDir 'app'
        $token2 = [System.Guid]::NewGuid().ToString('N')
        $workspace2 = Join-Path $tempDir ('.feather-cli-' + $token2)
        [void][System.IO.Directory]::CreateDirectory((Join-Path $workspace2 'app_generated'))
        [System.IO.File]::WriteAllText((Join-Path $workspace2 'app.generated.goose'), $marker, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText((Join-Path $workspace2 'app_generated\dispatchers.goose'), $marker, [System.Text.UTF8Encoding]::new($false))
        & $script:WriteOwner (Join-Path $workspace2 '.feather-cli-owner.json') 'workspace' $token2 $deadPid 12345 $sourcePath $tempDir 'app'
        $token3 = [System.Guid]::NewGuid().ToString('N')
        $workspace3 = Join-Path $tempDir ('.feather-cli-' + $token3)
        [void][System.IO.Directory]::CreateDirectory($workspace3)
        [System.IO.File]::WriteAllText((Join-Path $workspace3 'app.generated.goose'), $marker, [System.Text.UTF8Encoding]::new($false))
        $token4 = [System.Guid]::NewGuid().ToString('N')
        $workspace4 = Join-Path $tempDir ('.feather-cli-' + $token4)
        [void][System.IO.Directory]::CreateDirectory($workspace4)
        [System.IO.File]::WriteAllText((Join-Path $workspace4 'app.generated.goose'), $marker, [System.Text.UTF8Encoding]::new($false))
        & $script:WriteOwner (Join-Path $workspace4 '.feather-cli-owner.json') 'workspace' $token4 $PID $currentTicks $sourcePath $tempDir 'app'

        $sameStaleToken = [System.Guid]::NewGuid().ToString('N')
        $sameStaleRoot = Join-Path $tempDir ("app.feathercli$sameStaleToken.generated.goose")
        $sameStaleModule = Join-Path $tempDir ("app_feathercli${sameStaleToken}_generated")
        $sameStaleSidecar = Join-Path $tempDir ("app.feathercli$sameStaleToken.generated.build")
        $sameStaleOwner = Join-Path $tempDir ('.feathercli-' + $sameStaleToken + '.owner.json')
        [void][System.IO.Directory]::CreateDirectory($sameStaleModule)
        [System.IO.File]::WriteAllText($sameStaleRoot, $marker, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText((Join-Path $sameStaleModule 'dispatchers.goose'), $marker, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText($sameStaleSidecar, $marker, [System.Text.UTF8Encoding]::new($false))
        & $script:WriteOwner $sameStaleOwner 'same-dir' $sameStaleToken $deadPid 12345 $sourcePath $tempDir 'app'

        $sameActiveToken = [System.Guid]::NewGuid().ToString('N')
        $sameActiveRoot = Join-Path $tempDir ("app.feathercli$sameActiveToken.generated.goose")
        $sameActiveOwner = Join-Path $tempDir ('.feathercli-' + $sameActiveToken + '.owner.json')
        [System.IO.File]::WriteAllText($sameActiveRoot, $marker, [System.Text.UTF8Encoding]::new($false))
        & $script:WriteOwner $sameActiveOwner 'same-dir' $sameActiveToken $PID $currentTicks $sourcePath $tempDir 'app'

        $badToken = [System.Guid]::NewGuid().ToString('N')
        $badOwner = Join-Path $tempDir ('.feathercli-' + $badToken + '.owner.json')
        $badRoot = Join-Path $tempDir ("app.feathercli$badToken.generated.goose")
        [System.IO.File]::WriteAllText($badRoot, $marker, [System.Text.UTF8Encoding]::new($false))
        & $script:WriteOwner $badOwner 'same-dir' $badToken $deadPid 12345 $sourcePath $tempDir '..'

        $runStaleToken = [System.Guid]::NewGuid().ToString('N')
        $runStaleDir = Join-Path $tempRoot ('feather-cli-' + $runStaleToken)
        $createdRunDirs.Add($runStaleDir)
        [void][System.IO.Directory]::CreateDirectory($runStaleDir)
        [System.IO.File]::WriteAllText((Join-Path $runStaleDir 'app.exe'), 'stale-exe', [System.Text.UTF8Encoding]::new($false))
        & $script:WriteOwner (Join-Path $runStaleDir '.feather-cli-owner.json') 'run-temp' $runStaleToken $deadPid 12345 $sourcePath $tempDir 'app'
        $runActiveToken = [System.Guid]::NewGuid().ToString('N')
        $runActiveDir = Join-Path $tempRoot ('feather-cli-' + $runActiveToken)
        $createdRunDirs.Add($runActiveDir)
        [void][System.IO.Directory]::CreateDirectory($runActiveDir)
        [System.IO.File]::WriteAllText((Join-Path $runActiveDir 'app.exe'), 'active-exe', [System.Text.UTF8Encoding]::new($false))
        & $script:WriteOwner (Join-Path $runActiveDir '.feather-cli-owner.json') 'run-temp' $runActiveToken $PID $currentTicks $sourcePath $tempDir 'app'

        Remove-FeatherStaleStaging -InputDir $tempDir

        Assert-True (Test-Path -LiteralPath (Join-Path $workspace1 'notes.txt') -PathType Leaf) 'unrelated user file in stale workspace preserved'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $workspace1 'app.generated.goose'))) 'stale workspace generated root removed'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $workspace1 'app_generated'))) 'stale workspace generated module removed'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $workspace1 '.feather-cli-owner.json'))) 'stale workspace owner metadata removed'
        Assert-True (-not (Test-Path -LiteralPath $workspace2)) 'stale workspace directory removed when empty'
        Assert-True (Test-Path -LiteralPath (Join-Path $workspace3 'app.generated.goose')) 'workspace without owner metadata left untouched'
        Assert-True (Test-Path -LiteralPath (Join-Path $workspace4 'app.generated.goose')) 'active workspace left untouched'
        Assert-True (-not (Test-Path -LiteralPath $sameStaleRoot)) 'stale same-dir root removed'
        Assert-True (-not (Test-Path -LiteralPath $sameStaleModule)) 'stale same-dir module removed'
        Assert-True (-not (Test-Path -LiteralPath $sameStaleSidecar)) 'stale same-dir sidecar removed'
        Assert-True (-not (Test-Path -LiteralPath $sameStaleOwner)) 'stale same-dir owner removed'
        Assert-True (Test-Path -LiteralPath $sameActiveRoot) 'active same-dir root untouched'
        Assert-True (Test-Path -LiteralPath $sameActiveOwner) 'active same-dir owner untouched'
        Assert-True (Test-Path -LiteralPath $badRoot) 'owner with invalid stem rejected without deletion'
        Assert-True (Test-Path -LiteralPath $badOwner) 'invalid owner metadata retained'
        Assert-True (-not (Test-Path -LiteralPath $runStaleDir)) 'stale run temp directory removed'
        Assert-True (Test-Path -LiteralPath (Join-Path $runActiveDir 'app.exe')) 'active run temp directory untouched'
    } finally {
        foreach ($dir in $createdRunDirs) {
            if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
        }
        if (Test-Path -LiteralPath $tempDir) { Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Write-Output ''
Write-Output "Unit tests passed: $script:TestsPassed"
if ($script:TestsFailed -gt 0) {
    Write-Output "Unit tests failed: $script:TestsFailed"
    exit 1
}
Write-Output 'All Feather CLI unit tests passed.'
