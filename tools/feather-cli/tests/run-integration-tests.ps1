param(
    [string]$Cc = $env:GOOSE_CC
)
$ErrorActionPreference = 'Stop'

if (-not $Cc) {
    $defaultCc = 'E:\Tools\msys2\clang64\bin\clang.exe'
    if (Test-Path -LiteralPath $defaultCc) {
        $Cc = $defaultCc
    }
}
if (-not $Cc) {
    throw 'Set GOOSE_CC or pass -Cc <clang path>.'
}

$cliRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$cliCmd = Join-Path $cliRoot 'feather.cmd'
$cliPs1 = Join-Path $cliRoot 'feather.ps1'
$installScript = Join-Path $cliRoot 'install.ps1'
$repoRoot = (Resolve-Path (Join-Path $cliRoot '..\..')).Path
$generatorExamples = Join-Path $repoRoot 'tools\feather-generator\examples'
$tempRoot = Join-Path $cliRoot ('.integration-tmp-' + [System.Guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($tempRoot)
$script:ActiveProcesses = [System.Collections.Generic.List[object]]::new()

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

function Assert-NotMatch {
    param([string]$Text, [string]$Pattern, [string]$Message)
    if ($Text -match $Pattern) {
        throw "Assertion failed: $Message`nUnexpected pattern: $Pattern`nText: $Text"
    }
}

function New-CaseDirectory {
    param([string]$Name)
    $dir = Join-Path $tempRoot $Name
    [void][System.IO.Directory]::CreateDirectory($dir)
    return $dir
}

function Get-DirectoryNames {
    param([string]$Directory)
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { return @() }
    return @(Get-ChildItem -LiteralPath $Directory -Force | ForEach-Object { $_.Name } | Sort-Object)
}

function Assert-DirectoryNames {
    param([string]$Directory, [string[]]$Expected, [string]$Message)
    $actual = @(Get-DirectoryNames -Directory $Directory)
    $expectedSorted = @($Expected | Sort-Object)
    if (($actual -join '|') -cne ($expectedSorted -join '|')) {
        throw "Assertion failed: $Message`nExpected: $($expectedSorted -join ', ')`nActual:   $($actual -join ', ')"
    }
}

function Invoke-FeatherCli {
    param([string[]]$Arguments, [string]$WorkingDirectory)
    Push-Location -LiteralPath $WorkingDirectory
    try {
        $output = (& $cliCmd @Arguments 2>&1 | Out-String)
        $exitCode = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    return [pscustomobject]@{ ExitCode = $exitCode; Output = $output }
}

function Invoke-FeatherCliSeparate {
    param([string[]]$Arguments, [string]$WorkingDirectory)
    $errFile = Join-Path $tempRoot ('stderr-' + [System.Guid]::NewGuid().ToString('N') + '.txt')
    Push-Location -LiteralPath $WorkingDirectory
    try {
        $stdout = (& $cliCmd @Arguments 2>$errFile | Out-String)
        $exitCode = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    $stderr = ''
    if (Test-Path -LiteralPath $errFile) {
        $stderr = [System.IO.File]::ReadAllText($errFile)
        Remove-Item -LiteralPath $errFile -Force -ErrorAction SilentlyContinue
    }
    return [pscustomobject]@{ ExitCode = $exitCode; StdOut = $stdout; StdErr = $stderr }
}

function Invoke-Executable {
    param([string]$Path, [string[]]$Arguments = @(), [string]$WorkingDirectory)
    Push-Location -LiteralPath $WorkingDirectory
    try {
        $output = (& $Path @Arguments 2>&1 | Out-String)
        $exitCode = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    return [pscustomobject]@{ ExitCode = $exitCode; Output = $output }
}

function Get-FeatherImportPath {
    param([string]$Directory)
    $sourceRoot = Join-Path $repoRoot 'src'
    return [System.IO.Path]::GetRelativePath($Directory, $sourceRoot).Replace('\', '/')
}

function Write-AppSource {
    param([string]$Directory, [string]$FileName, [string]$Body)
    $path = Join-Path $Directory $FileName
    $text = "import feather from `"$(Get-FeatherImportPath -Directory $Directory)`";`n`n" + $Body
    [System.IO.File]::WriteAllText($path, $text, [System.Text.UTF8Encoding]::new($false))
    return $path
}

function Copy-ExampleWithImport {
    param([string]$SourceName, [string]$Directory, [string]$TargetName)
    $sourcePath = Join-Path $generatorExamples $SourceName
    $targetPath = Join-Path $Directory $TargetName
    $text = [System.IO.File]::ReadAllText($sourcePath)
    $importPath = Get-FeatherImportPath -Directory $Directory
    $text = [regex]::Replace($text, 'import feather from "[^"]+";', "import feather from `"$importPath`";")
    [System.IO.File]::WriteAllText($targetPath, $text, [System.Text.UTF8Encoding]::new($false))
    return $targetPath
}

function Get-FileSha256 {
    param([string]$Path)
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash
}

function Start-FeatherBackground {
    param([string[]]$Arguments, [string]$WorkingDirectory, [string]$StdOutFile, [string]$StdErrFile)
    $argumentLine = @('-NoProfile', '-File', $cliPs1) + $Arguments
    $process = Start-Process -FilePath 'pwsh' -ArgumentList $argumentLine -WorkingDirectory $WorkingDirectory -PassThru -WindowStyle Hidden -RedirectStandardOutput $StdOutFile -RedirectStandardError $StdErrFile
    $script:ActiveProcesses.Add($process)
    return $process
}

function Stop-ProcessSafe {
    param([object]$Process)
    if ($null -eq $Process) { return }
    try {
        if (-not $Process.HasExited) {
            Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue
        }
    } catch { }
}

function Get-RunningFeatherApps {
    $prefix = Join-Path ([System.IO.Path]::GetTempPath()) 'feather-cli-'
    return @(Get-CimInstance Win32_Process -Filter "Name='app.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase) })
}

function Wait-ForHttpReady {
    param([string]$Url, [object]$Process, [string]$ErrorFile, [string]$Description)
    for ($i = 0; $i -lt 250; $i++) {
        if ($Process.HasExited) {
            $details = if (Test-Path -LiteralPath $ErrorFile) { [System.IO.File]::ReadAllText($ErrorFile) } else { '' }
            throw "$Description exited before becoming ready: $details"
        }
        curl.exe -sS --max-time 1 $Url 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { return }
        Start-Sleep -Milliseconds 100
    }
    throw "$Description did not become ready at $Url"
}

function Wait-ForNoFeatherApps {
    param([int]$TimeoutMs = 10000)
    $deadline = [System.DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ([System.DateTime]::UtcNow -lt $deadline) {
        if (@(Get-RunningFeatherApps).Count -eq 0) { return }
        Start-Sleep -Milliseconds 100
    }
    throw 'Feather application process did not terminate'
}

$nonserverBody = @'
fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("ok");
}

fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    print("built-app-ok\n");
}
'@

$argsBody = @'
import os;

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("ok");
}

fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    let a = args();
    for i in 1..a.len {
        write_stdout("ARG=");
        write_stdout(a[i]);
        write_stdout("\n");
    }
    write_stderr("RUNERR\n");
    exit(7);
}
'@

$badGooseBody = @'
fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    let x: i64 = "bad";
    res.status(200);
    res.content_type("text/plain");
    res.send("ok");
}

fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
}
'@

$badRegistrationBody = @'
fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("ok");
}

fn main() {
    let route = "/";
    let app = feather::create();
    app.get(route, HomeHandler);
}
'@

try {
    Write-Output '--- CLI help, version, and usage ---'
    $help = Invoke-FeatherCli -Arguments @('--help') -WorkingDirectory $tempRoot
    Assert-Equal $help.ExitCode 0 "global help failed: $($help.Output)"
    Assert-Match $help.Output 'Feather CLI 0\.17\.0' 'global help title'
    Assert-Match $help.Output 'generate\s+Write generated Goose source' 'global help lists generate'
    Assert-Match $help.Output 'check\s+Generate and typecheck' 'global help lists check'
    Assert-Match $help.Output 'build\s+Generate and build' 'global help lists build'
    Assert-Match $help.Output 'run\s+Generate, build, and execute' 'global help lists run'
    $version = Invoke-FeatherCli -Arguments @('--version') -WorkingDirectory $tempRoot
    Assert-Equal $version.ExitCode 0 'version failed'
    Assert-Match $version.Output 'feather 0\.17\.0' 'version output'
    foreach ($command in @('generate', 'check', 'build', 'run')) {
        $commandHelp = Invoke-FeatherCli -Arguments @($command, '--help') -WorkingDirectory $tempRoot
        Assert-Equal $commandHelp.ExitCode 0 "$command help failed"
        Assert-Match $commandHelp.Output "Usage:\s+feather $command" "$command help usage"
    }
    Assert-Equal (Invoke-FeatherCli -Arguments @() -WorkingDirectory $tempRoot).ExitCode 2 'missing command exit code'
    Assert-Equal (Invoke-FeatherCli -Arguments @('nope') -WorkingDirectory $tempRoot).ExitCode 2 'unknown command exit code'
    Assert-Equal (Invoke-FeatherCli -Arguments @('--bogus') -WorkingDirectory $tempRoot).ExitCode 2 'unknown option exit code'
    Assert-Equal (Invoke-FeatherCli -Arguments @('check') -WorkingDirectory $tempRoot).ExitCode 2 'missing source exit code'
    Assert-Equal (Invoke-FeatherCli -Arguments @('check', 'a.goose', 'b.goose') -WorkingDirectory $tempRoot).ExitCode 2 'multiple source exit code'
    Write-Output 'PASS help, version, and argument error exit codes'

    Write-Output '--- generate ---'
    $generateDir = New-CaseDirectory 'generate'
    $generateSource = Copy-ExampleWithImport -SourceName 'basic_app.goose' -Directory $generateDir -TargetName 'basic_app.goose'
    $generateHash = Get-FileSha256 -Path $generateSource
    $generateResult = Invoke-FeatherCli -Arguments @('generate', 'basic_app.goose') -WorkingDirectory $generateDir
    Assert-Equal $generateResult.ExitCode 0 "generate failed: $($generateResult.Output)"
    Assert-Match $generateResult.Output 'Feather Generator' 'generate title'
    Assert-Match $generateResult.Output 'Routes discovered: 5' 'generate route count'
    Assert-Match $generateResult.Output 'Handlers generated: 3' 'generate handler count'
    Assert-Match $generateResult.Output 'Middleware generated: 0' 'generate middleware count'
    Assert-Equal (Get-FileSha256 -Path $generateSource) $generateHash 'generate leaves source unchanged'
    Assert-True (Test-Path -LiteralPath (Join-Path $generateDir 'basic_app.generated.goose')) 'generate writes root'
    Assert-True (Test-Path -LiteralPath (Join-Path $generateDir 'basic_app_generated\dispatchers.goose')) 'generate writes module'
    Write-Output 'PASS generate delegates to existing generator and preserves source'

    Write-Output '--- check ---'
    $checkDir = New-CaseDirectory 'check'
    $checkSource = Write-AppSource -Directory $checkDir -FileName 'check_app.goose' -Body $nonserverBody
    $checkHash = Get-FileSha256 -Path $checkSource
    $checkBefore = Get-DirectoryNames -Directory $checkDir
    $checkResult = Invoke-FeatherCli -Arguments @('check', 'check_app.goose', '--cc', $Cc) -WorkingDirectory $checkDir
    Assert-Equal $checkResult.ExitCode 0 "check failed: $($checkResult.Output)"
    Assert-Match $checkResult.Output 'Feather Check' 'check title'
    Assert-Match $checkResult.Output 'Generator: completed' 'check generator completed'
    Assert-Match $checkResult.Output 'Goose compiler: completed' 'check compiler completed'
    Assert-Match $checkResult.Output 'Check passed\.' 'check success message'
    Assert-Equal (Get-FileSha256 -Path $checkSource) $checkHash 'check leaves source unchanged'
    Assert-DirectoryNames -Directory $checkDir -Expected $checkBefore -Message 'check leaves no generated artifacts'
    Write-Output 'PASS check validates generated application and cleans temporary artifacts'

    $checkBadGooseDir = New-CaseDirectory 'check-bad-goose'
    $checkBadGooseSource = Write-AppSource -Directory $checkBadGooseDir -FileName 'bad_goose.goose' -Body $badGooseBody
    $checkBadGoose = Invoke-FeatherCli -Arguments @('check', 'bad_goose.goose', '--cc', $Cc) -WorkingDirectory $checkBadGooseDir
    Assert-True ($checkBadGoose.ExitCode -ne 0) 'check invalid Goose returns nonzero'
    Assert-Match $checkBadGoose.Output 'Generator: completed' 'invalid Goose passes generator'
    Assert-Match $checkBadGoose.Output 'Goose compiler: failed' 'invalid Goose reports compiler failure'
    Assert-Match $checkBadGoose.Output 'expected a value of type i64' 'invalid Goose diagnostic passed through'
    Assert-DirectoryNames -Directory $checkBadGooseDir -Expected @('bad_goose.goose') -Message 'failed check cleans artifacts'
    Write-Output 'PASS check reports Goose compiler errors and cleans up'

    $checkBadGenDir = New-CaseDirectory 'check-bad-generation'
    $checkBadGenSource = Write-AppSource -Directory $checkBadGenDir -FileName 'bad_gen.goose' -Body $badRegistrationBody
    $checkBadGen = Invoke-FeatherCli -Arguments @('check', 'bad_gen.goose', '--cc', $Cc) -WorkingDirectory $checkBadGenDir
    Assert-Equal $checkBadGen.ExitCode 1 "generator error exit code should be 1, got $($checkBadGen.ExitCode)"
    Assert-Match $checkBadGen.Output 'Generator: failed' 'generator failure reported'
    Assert-Match $checkBadGen.Output 'bad_gen\.goose:12:13: dynamic route paths are not supported yet' 'generator diagnostic preserves original location'
    Assert-NotMatch $checkBadGen.Output 'Goose compiler: completed' 'generator failure does not run compiler'
    Assert-DirectoryNames -Directory $checkBadGenDir -Expected @('bad_gen.goose') -Message 'failed generator check cleans artifacts'
    Write-Output 'PASS check distinguishes generator errors from compiler errors'

    $routeDiagDir = New-CaseDirectory 'check-route-diagnostics'
    $invalidRouteBody = @'
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}

fn main() {
    let app = feather::create();
    app.get("users", HomeHandler);
    app.listen(18085);
}
'@
    [void](Write-AppSource -Directory $routeDiagDir -FileName 'invalid_route.goose' -Body $invalidRouteBody)
    $invalidRoute = Invoke-FeatherCli -Arguments @('check', 'invalid_route.goose', '--cc', $Cc) -WorkingDirectory $routeDiagDir
    Assert-Equal $invalidRoute.ExitCode 1 'invalid route generator exit code'
    Assert-Match $invalidRoute.Output 'invalid_route\.goose:7:13: invalid route path' 'invalid route diagnostic preserves original location'
    Assert-Match $invalidRoute.Output "Reason: route pattern 'users' must start with '/'\." 'invalid route reason includes offending pattern and correction'
    $duplicateRouteBody = @'
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}

fn main() {
    let app = feather::create();
    app.get("/same", HomeHandler);
    app.get("/same", HomeHandler);
    app.listen(18085);
}
'@
    [void](Write-AppSource -Directory $routeDiagDir -FileName 'duplicate_route.goose' -Body $duplicateRouteBody)
    $duplicateRoute = Invoke-FeatherCli -Arguments @('check', 'duplicate_route.goose', '--cc', $Cc) -WorkingDirectory $routeDiagDir
    Assert-Equal $duplicateRoute.ExitCode 1 'duplicate route generator exit code'
    Assert-Match $duplicateRoute.Output 'duplicate_route\.goose:8:13: duplicate route registration' 'duplicate route diagnostic preserves original location'
    Assert-Match $duplicateRoute.Output 'GET /same duplicates /same registered at .*duplicate_route\.goose:7:13' 'duplicate route diagnostic names previous registration'
    Assert-DirectoryNames -Directory $routeDiagDir -Expected @('duplicate_route.goose', 'invalid_route.goose') -Message 'route diagnostics leave no generated artifacts'
    Write-Output 'PASS check surfaces invalid and duplicate route diagnostics'

    $missingResult = Invoke-FeatherCli -Arguments @('check', 'missing.goose') -WorkingDirectory $checkDir
    Assert-Equal $missingResult.ExitCode 1 'missing source exit code'
    Assert-Match $missingResult.Output 'input file does not exist' 'missing source message'
    Assert-DirectoryNames -Directory $checkDir -Expected $checkBefore -Message 'missing source creates no artifacts'
    $missingCompiler = Invoke-FeatherCli -Arguments @('check', 'check_app.goose', '--goose', (Join-Path $tempRoot 'no goose\goose.exe')) -WorkingDirectory $checkDir
    Assert-Equal $missingCompiler.ExitCode 1 'missing compiler exit code'
    Assert-Match $missingCompiler.Output 'Goose compiler not found' 'missing compiler message'
    Assert-NotMatch $missingCompiler.Output 'Generator:' 'missing compiler fails before generation'
    Assert-DirectoryNames -Directory $checkDir -Expected $checkBefore -Message 'missing compiler creates no artifacts'
    $gooseJunction = Join-Path $tempRoot 'goose tools'
    New-Item -ItemType Junction -Path $gooseJunction -Target (Split-Path ((Get-Command goose).Source) -Parent) | Out-Null
    try {
        $overrideCompiler = Invoke-FeatherCli -Arguments @('check', 'check_app.goose', '--goose', (Join-Path $gooseJunction 'goose.exe')) -WorkingDirectory $checkDir
        Assert-Equal $overrideCompiler.ExitCode 0 "explicit compiler path with spaces failed: $($overrideCompiler.Output)"
        Assert-Match $overrideCompiler.Output 'Check passed\.' 'explicit compiler override used'
    } finally {
        if (Test-Path -LiteralPath $gooseJunction) { [System.IO.Directory]::Delete($gooseJunction) }
    }
    Assert-DirectoryNames -Directory $checkDir -Expected $checkBefore -Message 'compiler override creates no artifacts'
    Write-Output 'PASS check reports missing source, missing compiler, and resolves compiler path with spaces'

    Write-Output '--- compiler version detection ---'
    $fakeGooseDir = New-CaseDirectory 'fake goose compiler'
    $fakeWrongSource = Join-Path $fakeGooseDir 'fake_wrong.c'
    [System.IO.File]::WriteAllText($fakeWrongSource, @'
#include <stdio.h>
#include <string.h>
int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "version") == 0) {
        puts("goose v2026.5 (runtime fake)");
        return 0;
    }
    return 1;
}
'@, [System.Text.UTF8Encoding]::new($false))
    $fakeWrongExe = Join-Path $fakeGooseDir 'fake goose.exe'
    & $Cc -o $fakeWrongExe $fakeWrongSource 2>&1 | Out-String | ForEach-Object { if ($_.Trim()) { Write-Output $_ } }
    Assert-Equal $LASTEXITCODE 0 'fake goose compile (wrong version)'
    $unsupported = Invoke-FeatherCli -Arguments @('check', 'check_app.goose', '--goose', $fakeWrongExe) -WorkingDirectory $checkDir
    Assert-Equal $unsupported.ExitCode 1 'unsupported Goose version exit code'
    Assert-Match $unsupported.Output "unsupported Goose compiler version 'v2026\.5'" 'unsupported Goose version message'
    Assert-Match $unsupported.Output 'Feather is verified only with Goose v2026\.6' 'unsupported Goose version actionable guidance'
    Assert-Match $unsupported.Output 'feather check:' 'unsupported Goose version command prefix'
    Assert-NotMatch $unsupported.Output 'Generator:' 'unsupported Goose version fails before generation'
    Assert-DirectoryNames -Directory $checkDir -Expected $checkBefore -Message 'unsupported Goose version creates no artifacts'

    $fakeFailSource = Join-Path $fakeGooseDir 'fake_fail.c'
    [System.IO.File]::WriteAllText($fakeFailSource, "int main(void) { return 2; }`n", [System.Text.UTF8Encoding]::new($false))
    $fakeFailExe = Join-Path $fakeGooseDir 'fake fail.exe'
    & $Cc -o $fakeFailExe $fakeFailSource 2>&1 | Out-String | ForEach-Object { if ($_.Trim()) { Write-Output $_ } }
    Assert-Equal $LASTEXITCODE 0 'fake goose compile (version failure)'
    $versionFailure = Invoke-FeatherCli -Arguments @('check', 'check_app.goose', '--goose', $fakeFailExe) -WorkingDirectory $checkDir
    Assert-Equal $versionFailure.ExitCode 1 'Goose version check failure exit code'
    Assert-Match $versionFailure.Output 'could not determine Goose compiler version' 'Goose version failure message'
    Assert-NotMatch $versionFailure.Output 'Generator:' 'Goose version failure stops before generation'
    Assert-DirectoryNames -Directory $checkDir -Expected $checkBefore -Message 'Goose version failure creates no artifacts'
    Write-Output 'PASS compiler version detection rejects unsupported or unresponsive Goose compilers'

    Write-Output '--- build ---'
    $buildDir = New-CaseDirectory 'build'
    $buildSource = Write-AppSource -Directory $buildDir -FileName 'build_app.goose' -Body $nonserverBody
    $buildResult = Invoke-FeatherCli -Arguments @('build', 'build_app.goose', '--cc', $Cc) -WorkingDirectory $buildDir
    Assert-Equal $buildResult.ExitCode 0 "build failed: $($buildResult.Output)"
    Assert-Match $buildResult.Output 'Feather Build' 'build title'
    Assert-Match $buildResult.Output 'Generator: completed' 'build generator completed'
    Assert-Match $buildResult.Output 'Goose compiler: completed' 'build compiler completed'
    Assert-Match $buildResult.Output 'Build successful\.' 'build success message'
    Assert-Match $buildResult.Output 'Output: build_app\.exe' 'build reports output path'
    $buildExe = Join-Path $buildDir 'build_app.exe'
    Assert-True (Test-Path -LiteralPath $buildExe -PathType Leaf) 'build produces executable'
    $builtRun = Invoke-Executable -Path $buildExe -WorkingDirectory $buildDir
    Assert-Equal $builtRun.ExitCode 0 'built executable exit code'
    Assert-Match $builtRun.Output 'built-app-ok' 'built executable runs'
    Assert-DirectoryNames -Directory $buildDir -Expected @('build_app.goose', 'build_app.exe') -Message 'build cleans generated artifacts'

    $explicitOut = 'build dir\named app.exe'
    $buildExplicit = Invoke-FeatherCli -Arguments @('build', 'build_app.goose', '--cc', $Cc, '--out', $explicitOut) -WorkingDirectory $buildDir
    Assert-Equal $buildExplicit.ExitCode 0 "explicit output build failed: $($buildExplicit.Output)"
    Assert-Match $buildExplicit.Output 'Output: build dir/named app\.exe' 'explicit output path reported'
    $explicitExe = Join-Path $buildDir $explicitOut
    Assert-True (Test-Path -LiteralPath $explicitExe -PathType Leaf) 'explicit output executable exists'
    Assert-Match (Invoke-Executable -Path $explicitExe -WorkingDirectory $buildDir).Output 'built-app-ok' 'explicit output executable runs'

    [System.IO.File]::WriteAllText($buildExe, 'sentinel-executable', [System.Text.UTF8Encoding]::new($false))
    $protected = Invoke-FeatherCli -Arguments @('build', 'build_app.goose', '--cc', $Cc) -WorkingDirectory $buildDir
    Assert-Equal $protected.ExitCode 1 'existing output protection exit code'
    Assert-Match $protected.Output 'output already exists: build_app\.exe' 'existing output protection message'
    Assert-Equal ([System.IO.File]::ReadAllText($buildExe)) 'sentinel-executable' 'existing executable left untouched'
    $overwrite = Invoke-FeatherCli -Arguments @('build', 'build_app.goose', '--cc', $Cc, '--out', 'build_app.exe') -WorkingDirectory $buildDir
    Assert-Equal $overwrite.ExitCode 0 "explicit overwrite failed: $($overwrite.Output)"
    Assert-Match (Invoke-Executable -Path $buildExe -WorkingDirectory $buildDir).Output 'built-app-ok' 'explicit overwrite runs'
    Assert-DirectoryNames -Directory $buildDir -Expected @('build_app.goose', 'build_app.exe', 'build dir') -Message 'build leaves only original and requested outputs'
    Write-Output 'PASS build produces executable, handles explicit output, and protects existing executable'

    $buildBadGenDir = New-CaseDirectory 'build-bad-generation'
    [void](Write-AppSource -Directory $buildBadGenDir -FileName 'bad_gen.goose' -Body $badRegistrationBody)
    $buildBadGen = Invoke-FeatherCli -Arguments @('build', 'bad_gen.goose', '--cc', $Cc) -WorkingDirectory $buildBadGenDir
    Assert-Equal $buildBadGen.ExitCode 1 'failed generation build exit code'
    Assert-Match $buildBadGen.Output 'Generator: failed' 'failed build reports generator failure'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $buildBadGenDir 'bad_gen.exe'))) 'failed generation produces no executable'
    Assert-DirectoryNames -Directory $buildBadGenDir -Expected @('bad_gen.goose') -Message 'failed generation build cleans artifacts'
    Write-Output 'PASS build failed generation returns nonzero and cleans up'

    $buildBadGooseDir = New-CaseDirectory 'build-bad-goose'
    [void](Write-AppSource -Directory $buildBadGooseDir -FileName 'bad_goose.goose' -Body $badGooseBody)
    $buildBadGoose = Invoke-FeatherCli -Arguments @('build', 'bad_goose.goose', '--cc', $Cc) -WorkingDirectory $buildBadGooseDir
    Assert-Equal $buildBadGoose.ExitCode 1 'failed compilation build exit code'
    Assert-Match $buildBadGoose.Output 'Generator: completed' 'failed compilation passed generator'
    Assert-Match $buildBadGoose.Output 'Goose compiler: failed' 'failed compilation reported'
    Assert-Match $buildBadGoose.Output 'expected a value of type i64' 'failed compilation diagnostic'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $buildBadGooseDir 'bad_goose.exe'))) 'failed compilation produces no executable'
    Assert-DirectoryNames -Directory $buildBadGooseDir -Expected @('bad_goose.goose') -Message 'failed compilation build cleans artifacts'
    Write-Output 'PASS build failed compilation returns nonzero and cleans up'

    Write-Output '--- sidecar build, check, run ---'
    $sidecarDir = New-CaseDirectory 'sidecar'
    $sidecarGoose = Copy-ExampleWithImport -SourceName 'sidecar_app.goose' -Directory $sidecarDir -TargetName 'sidecar_app.goose'
    [System.IO.File]::Copy((Join-Path $generatorExamples 'sidecar_app.build'), (Join-Path $sidecarDir 'sidecar_app.build'))
    [System.IO.File]::Copy((Join-Path $generatorExamples 'sidecar_helper.c'), (Join-Path $sidecarDir 'sidecar_helper.c'))
    $sidecarBuildPath = Join-Path $sidecarDir 'sidecar_app.build'
    $sidecarHash = Get-FileSha256 -Path $sidecarBuildPath
    $sidecarSourceHash = Get-FileSha256 -Path $sidecarGoose
    $sidecarCheck = Invoke-FeatherCli -Arguments @('check', 'sidecar_app.goose', '--cc', $Cc) -WorkingDirectory $sidecarDir
    Assert-Equal $sidecarCheck.ExitCode 0 "sidecar check failed: $($sidecarCheck.Output)"
    Assert-DirectoryNames -Directory $sidecarDir -Expected @('sidecar_app.goose', 'sidecar_app.build', 'sidecar_helper.c') -Message 'sidecar check cleans artifacts'
    $sidecarBuild = Invoke-FeatherCli -Arguments @('build', 'sidecar_app.goose', '--cc', $Cc) -WorkingDirectory $sidecarDir
    Assert-Equal $sidecarBuild.ExitCode 0 "sidecar build failed: $($sidecarBuild.Output)"
    Assert-Match $sidecarBuild.Output 'Build successful\.' 'sidecar build success'
    Assert-Match $sidecarBuild.Output 'Output: sidecar_app_built\.exe' 'sidecar output setting preserved'
    Assert-Equal (Get-FileSha256 -Path $sidecarBuildPath) $sidecarHash 'original sidecar unchanged'
    Assert-Equal (Get-FileSha256 -Path $sidecarGoose) $sidecarSourceHash 'original sidecar source unchanged'
    $sidecarExe = Join-Path $sidecarDir 'sidecar_app_built.exe'
    Assert-True (Test-Path -LiteralPath $sidecarExe -PathType Leaf) 'sidecar executable exists'
    $sidecarExeRun = Invoke-Executable -Path $sidecarExe -WorkingDirectory $sidecarDir
    Assert-Equal $sidecarExeRun.ExitCode 0 'sidecar executable run exit code'
    Assert-Match $sidecarExeRun.Output '42 1' 'sidecar C flags and routes ran'
    Assert-DirectoryNames -Directory $sidecarDir -Expected @('sidecar_app.goose', 'sidecar_app.build', 'sidecar_helper.c', 'sidecar_app_built.exe') -Message 'sidecar build cleans artifacts'
    $sidecarExplicit = Invoke-FeatherCli -Arguments @('build', 'sidecar_app.goose', '--cc', $Cc, '--out', 'custom dir\sidecar copy.exe') -WorkingDirectory $sidecarDir
    Assert-Equal $sidecarExplicit.ExitCode 0 "sidecar explicit output failed: $($sidecarExplicit.Output)"
    $sidecarCustomExe = Join-Path $sidecarDir 'custom dir\sidecar copy.exe'
    Assert-True (Test-Path -LiteralPath $sidecarCustomExe -PathType Leaf) 'sidecar explicit executable exists'
    Assert-Match (Invoke-Executable -Path $sidecarCustomExe -WorkingDirectory $sidecarDir).Output '42 1' 'sidecar explicit executable runs with preserved flags and linker settings'
    $sidecarRun = Invoke-FeatherCliSeparate -Arguments @('run', 'sidecar_app.goose', '--cc', $Cc) -WorkingDirectory $sidecarDir
    Assert-Equal $sidecarRun.ExitCode 0 "sidecar run failed: $($sidecarRun.StdErr)"
    Assert-Match $sidecarRun.StdOut '42 1' 'sidecar run executes with C helper'
    Assert-DirectoryNames -Directory $sidecarDir -Expected @('sidecar_app.goose', 'sidecar_app.build', 'sidecar_helper.c', 'sidecar_app_built.exe', 'custom dir') -Message 'sidecar run cleans artifacts'
    Write-Output 'PASS sidecar check/build/run preserve C settings, linker settings, and sidecar output'

    Write-Output '--- sidecar relative and absolute C paths with spaces ---'
    $sidecarPathsDir = New-CaseDirectory 'sidecar paths with spaces & plus+paren(1)'
    $helperDir = Join-Path $sidecarPathsDir 'C helpers'
    [void][System.IO.Directory]::CreateDirectory($helperDir)
    $helperFile = Join-Path $helperDir 'my helper.c'
    [System.IO.File]::WriteAllText($helperFile, @'
#ifndef FEATHER_SIDECAR_TEST
#error FEATHER_SIDECAR_TEST must be defined
#endif
#include <stdint.h>
int64_t feather_sidecar_value(void) { return 43; }
'@, [System.Text.UTF8Encoding]::new($false))
    $sidecarSpacesBody = @'
extern fn feather_sidecar_value() -> i64;
fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("sidecar");
}
fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    print(feather_sidecar_value(), "\n");
}
'@
    $sidecarSpacesSource = Write-AppSource -Directory $sidecarPathsDir -FileName 'my app.goose' -Body $sidecarSpacesBody
    $sidecarSpacesBuild = Join-Path $sidecarPathsDir 'my app.build'
    [System.IO.File]::WriteAllText($sidecarSpacesBuild, @'
c_sources = ["C helpers/my helper.c"];
c_flags_cc = ["-DFEATHER_SIDECAR_TEST=1"];
c_libs_windows = ["ws2_32"];
output = "out name";
'@, [System.Text.UTF8Encoding]::new($false))
    $sidecarSpacesHash = Get-FileSha256 -Path $sidecarSpacesBuild
    $sidecarSpacesResult = Invoke-FeatherCli -Arguments @('build', 'my app.goose', '--cc', $Cc) -WorkingDirectory $sidecarPathsDir
    Assert-Equal $sidecarSpacesResult.ExitCode 0 "sidecar spaces build failed: $($sidecarSpacesResult.Output)"
    Assert-Match $sidecarSpacesResult.Output 'Output: out name\.exe' 'sidecar output with space reported'
    $sidecarSpacesExe = Join-Path $sidecarPathsDir 'out name.exe'
    Assert-True (Test-Path -LiteralPath $sidecarSpacesExe -PathType Leaf) 'sidecar output with space exists'
    Assert-Match (Invoke-Executable -Path $sidecarSpacesExe -WorkingDirectory $sidecarPathsDir).Output '43' 'relative sidecar C path with spaces compiled and linked'
    Assert-Equal (Get-FileSha256 -Path $sidecarSpacesBuild) $sidecarSpacesHash 'sidecar with spaces unchanged'
    $sidecarSpacesRun = Invoke-FeatherCliSeparate -Arguments @('run', 'my app.goose', '--cc', $Cc) -WorkingDirectory $sidecarPathsDir
    Assert-Equal $sidecarSpacesRun.ExitCode 0 "sidecar spaces run failed: $($sidecarSpacesRun.StdErr)"
    Assert-Match $sidecarSpacesRun.StdOut '43' 'sidecar spaces run output'
    Assert-DirectoryNames -Directory $sidecarPathsDir -Expected @('C helpers', 'my app.goose', 'my app.build', 'out name.exe') -Message 'sidecar spaces build/run cleans artifacts'

    $absoluteHelper = $helperFile.Replace('\', '/')
    [System.IO.File]::WriteAllText($sidecarSpacesBuild, "c_sources = [`"$absoluteHelper`"];`nc_flags_cc = [`"-DFEATHER_SIDECAR_TEST=1`"];`nc_libs_windows = [`"ws2_32`"];`noutput = `"absolute_out`";`n", [System.Text.UTF8Encoding]::new($false))
    $sidecarAbsResult = Invoke-FeatherCli -Arguments @('build', 'my app.goose', '--cc', $Cc, '--out', 'absolute custom.exe') -WorkingDirectory $sidecarPathsDir
    Assert-Equal $sidecarAbsResult.ExitCode 0 "sidecar absolute source build failed: $($sidecarAbsResult.Output)"
    $sidecarAbsExe = Join-Path $sidecarPathsDir 'absolute custom.exe'
    Assert-True (Test-Path -LiteralPath $sidecarAbsExe -PathType Leaf) 'absolute sidecar source executable exists'
    Assert-Match (Invoke-Executable -Path $sidecarAbsExe -WorkingDirectory $sidecarPathsDir).Output '43' 'absolute sidecar C path compiled and linked'
    Assert-DirectoryNames -Directory $sidecarPathsDir -Expected @('C helpers', 'my app.goose', 'my app.build', 'out name.exe', 'absolute custom.exe') -Message 'absolute sidecar build cleans artifacts'
    Write-Output 'PASS sidecar relative/absolute paths and special-character directories preserve C settings'

    Write-Output '--- run ---'
    $runDir = New-CaseDirectory 'run'
    $argsSource = Write-AppSource -Directory $runDir -FileName 'args app.goose' -Body $argsBody
    $argsHash = Get-FileSha256 -Path $argsSource
    $runArgs = Invoke-FeatherCliSeparate -Arguments @('run', 'args app.goose', '--cc', $Cc, '--', '--port', '8080', 'two words', '-x') -WorkingDirectory $runDir
    Assert-Equal $runArgs.ExitCode 7 "run should preserve application exit code 7, got $($runArgs.ExitCode): $($runArgs.StdErr)"
    Assert-Match $runArgs.StdOut 'ARG=--port' 'run forwards option-like argument'
    Assert-Match $runArgs.StdOut 'ARG=8080' 'run forwards numeric argument'
    Assert-Match $runArgs.StdOut 'ARG=two words' 'run forwards argument with spaces'
    Assert-Match $runArgs.StdOut 'ARG=-x' 'run forwards short option argument'
    Assert-NotMatch $runArgs.StdOut 'RUNERR' 'run keeps stderr separate from stdout'
    Assert-Match $runArgs.StdErr 'RUNERR' 'run forwards application stderr'
    Assert-Equal (Get-FileSha256 -Path $argsSource) $argsHash 'run leaves source unchanged'
    Assert-DirectoryNames -Directory $runDir -Expected @('args app.goose') -Message 'run cleans staging and temporary executable'

    $specialErrFile = Join-Path $tempRoot 'special-stderr.txt'
    Push-Location -LiteralPath $runDir
    try {
        $specialOut = (& pwsh -NoProfile -File $cliPs1 run 'args app.goose' --cc $Cc -- 'a&b' 'a^b' 2>$specialErrFile | Out-String)
        $specialCode = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    Assert-Equal $specialCode 7 'direct PowerShell launcher preserves application exit code with cmd metacharacters'
    Assert-Match $specialOut 'ARG=a&b' 'direct PowerShell launcher forwards ampersand argument'
    Assert-Match $specialOut 'ARG=a\^b' 'direct PowerShell launcher forwards caret argument'
    Assert-Match ([System.IO.File]::ReadAllText($specialErrFile)) 'RUNERR' 'direct PowerShell launcher forwards application stderr'
    Remove-Item -LiteralPath $specialErrFile -Force -ErrorAction SilentlyContinue
    Assert-DirectoryNames -Directory $runDir -Expected @('args app.goose') -Message 'direct PowerShell run cleans artifacts'

    $runOkSource = Write-AppSource -Directory $runDir -FileName 'run_ok.goose' -Body $nonserverBody
    $runOk = Invoke-FeatherCliSeparate -Arguments @('run', 'run_ok.goose', '--cc', $Cc) -WorkingDirectory $runDir
    Assert-Equal $runOk.ExitCode 0 "run success failed: $($runOk.StdErr)"
    Assert-Match $runOk.StdOut 'built-app-ok' 'run forwards application stdout'
    Assert-NotMatch $runOk.StdOut '^built ' 'run keeps compiler build line off application stdout'
    Assert-DirectoryNames -Directory $runDir -Expected @('args app.goose', 'run_ok.goose') -Message 'run success cleans temporary files'

    $runBadGenDir = New-CaseDirectory 'run-bad-generation'
    [void](Write-AppSource -Directory $runBadGenDir -FileName 'bad_gen.goose' -Body $badRegistrationBody)
    $runBadGen = Invoke-FeatherCliSeparate -Arguments @('run', 'bad_gen.goose', '--cc', $Cc) -WorkingDirectory $runBadGenDir
    Assert-Equal $runBadGen.ExitCode 1 'run failed generation exit code'
    Assert-Match ($runBadGen.StdOut + $runBadGen.StdErr) 'feather run: generator failed' 'run reports generator failure'
    Assert-Match ($runBadGen.StdOut + $runBadGen.StdErr) 'dynamic route paths are not supported yet' 'run generator diagnostic'
    Assert-DirectoryNames -Directory $runBadGenDir -Expected @('bad_gen.goose') -Message 'run failed generation cleans artifacts'

    $runBadGooseDir = New-CaseDirectory 'run-bad-goose'
    [void](Write-AppSource -Directory $runBadGooseDir -FileName 'bad_goose.goose' -Body $badGooseBody)
    $runBadGoose = Invoke-FeatherCliSeparate -Arguments @('run', 'bad_goose.goose', '--cc', $Cc) -WorkingDirectory $runBadGooseDir
    Assert-Equal $runBadGoose.ExitCode 1 'run failed compilation exit code'
    Assert-Match $runBadGoose.StdErr 'expected a value of type i64' 'run compiler diagnostic forwarded to stderr'
    Assert-DirectoryNames -Directory $runBadGooseDir -Expected @('bad_goose.goose') -Message 'run failed compilation cleans artifacts'
    Write-Output 'PASS run forwards args/streams/exit code and cleans up on success and failure'

    Write-Output '--- run termination cleanup ---'
    $stopDir = New-CaseDirectory 'run-stop'
    $serverBody = @'
fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("stop-test");
}

fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.listen(18086);
}
'@
    [void](Write-AppSource -Directory $stopDir -FileName 'server_app.goose' -Body $serverBody)
    $tempPrefix = Join-Path ([System.IO.Path]::GetTempPath()) 'feather-cli-'
    $tempBefore = @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Directory -Filter 'feather-cli-*' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    $stopOut = Join-Path $tempRoot 'stop-out.txt'
    $stopErr = Join-Path $tempRoot 'stop-err.txt'
    $stopProcess = Start-FeatherBackground -Arguments @('run', 'server_app.goose', '--cc', $Cc) -WorkingDirectory $stopDir -StdOutFile $stopOut -StdErrFile $stopErr
    try {
        $ready = $false
        for ($i = 0; $i -lt 250; $i++) {
            if ($stopProcess.HasExited) {
                throw "feather run exited before server became ready: $([System.IO.File]::ReadAllText($stopErr))"
            }
            curl.exe -sS --max-time 1 'http://127.0.0.1:18086/' 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $ready = $true
                break
            }
            Start-Sleep -Milliseconds 100
        }
        Assert-True $ready 'run server became ready on port 18086'
        $workspaceDuringRun = @(Get-ChildItem -LiteralPath $stopDir -Force -Directory -Filter '.feather-cli-*')
        Assert-True ($workspaceDuringRun.Count -eq 1) 'staging workspace exists while application runs'
        $newTempDirs = @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Directory -Filter 'feather-cli-*' -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notin $tempBefore })
        Assert-True ($newTempDirs.Count -ge 1) 'run temporary executable directory exists while application runs'
        $appProcess = Get-CimInstance Win32_Process -Filter "Name='app.exe'" | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($tempPrefix, [System.StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
        Assert-True ($null -ne $appProcess) 'found running application process'
        Stop-Process -Id $appProcess.ProcessId -Force -ErrorAction Stop
        $exited = $stopProcess.WaitForExit(20000)
        Assert-True $exited 'feather run exits after application termination'
        Assert-True ($stopProcess.ExitCode -ne 0) 'terminated application yields nonzero exit code'
    } finally {
        Stop-ProcessSafe -Process $stopProcess
        Get-CimInstance Win32_Process -Filter "Name='app.exe'" | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($tempPrefix, [System.StringComparison]::OrdinalIgnoreCase) } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    }
    Assert-DirectoryNames -Directory $stopDir -Expected @('server_app.goose') -Message 'terminated run cleans staging workspace'
    $newTempAfter = @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Directory -Filter 'feather-cli-*' -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notin $tempBefore })
    Assert-Equal $newTempAfter.Count 0 'terminated run cleans temporary executable directory'
    Write-Output 'PASS run termination cleans staging and temporary executable'

    Write-Output '--- stale workspace recovery and active workspace protection ---'
    $recoveryDir = New-CaseDirectory 'recovery'
    $recoveryBody = @'
fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("recovery-test");
}
fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.listen(18087);
}
'@
    [void](Write-AppSource -Directory $recoveryDir -FileName 'recovery_server.goose' -Body $recoveryBody)
    $tempDirsBeforeRecovery = @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Directory -Filter 'feather-cli-*' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    $recoveryOut1 = Join-Path $tempRoot 'recovery-out1.txt'
    $recoveryErr1 = Join-Path $tempRoot 'recovery-err1.txt'
    $recoveryProc1 = Start-FeatherBackground -Arguments @('run', 'recovery_server.goose', '--cc', $Cc) -WorkingDirectory $recoveryDir -StdOutFile $recoveryOut1 -StdErrFile $recoveryErr1
    try {
        Wait-ForHttpReady -Url 'http://127.0.0.1:18087/' -Process $recoveryProc1 -ErrorFile $recoveryErr1 -Description 'recovery run server'
        $staleWorkspaces = @(Get-ChildItem -LiteralPath $recoveryDir -Force -Directory -Filter '.feather-cli-*')
        Assert-Equal $staleWorkspaces.Count 1 'stale test produced one staging workspace'
        Assert-True (Test-Path -LiteralPath (Join-Path $staleWorkspaces[0].FullName '.feather-cli-owner.json') -PathType Leaf) 'workspace owner metadata written'
        Stop-Process -Id $recoveryProc1.Id -Force -ErrorAction Stop
        [void]$recoveryProc1.WaitForExit(10000)
        foreach ($appProcess in @(Get-RunningFeatherApps)) { Stop-Process -Id $appProcess.ProcessId -Force -ErrorAction SilentlyContinue }
        Wait-ForNoFeatherApps
        Assert-True (Test-Path -LiteralPath $staleWorkspaces[0].FullName -PathType Container) 'hard-killed CLI leaves stale workspace before recovery'
        $recovered = Invoke-FeatherCli -Arguments @('check', 'recovery_server.goose', '--cc', $Cc) -WorkingDirectory $recoveryDir
        Assert-Equal $recovered.ExitCode 0 "check after stale workspace recovery failed: $($recovered.Output)"
        Assert-Match $recovered.Output 'Check passed\.' 'recovery check succeeds'
        Assert-DirectoryNames -Directory $recoveryDir -Expected @('recovery_server.goose') -Message 'stale workspace removed by next CLI invocation'
        $tempDirsAfterRecovery = @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Directory -Filter 'feather-cli-*' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        Assert-Equal (@($tempDirsAfterRecovery | Where-Object { $_ -notin $tempDirsBeforeRecovery }).Count) 0 'stale run temp directory removed during recovery'
    } finally {
        Stop-ProcessSafe -Process $recoveryProc1
        foreach ($appProcess in @(Get-RunningFeatherApps)) { Stop-Process -Id $appProcess.ProcessId -Force -ErrorAction SilentlyContinue }
        Wait-ForNoFeatherApps -TimeoutMs 5000
    }

    $recoveryOut2 = Join-Path $tempRoot 'recovery-out2.txt'
    $recoveryErr2 = Join-Path $tempRoot 'recovery-err2.txt'
    $recoveryProc2 = Start-FeatherBackground -Arguments @('run', 'recovery_server.goose', '--cc', $Cc) -WorkingDirectory $recoveryDir -StdOutFile $recoveryOut2 -StdErrFile $recoveryErr2
    try {
        Wait-ForHttpReady -Url 'http://127.0.0.1:18087/' -Process $recoveryProc2 -ErrorFile $recoveryErr2 -Description 'active workspace server'
        $activeWorkspaces = @(Get-ChildItem -LiteralPath $recoveryDir -Force -Directory -Filter '.feather-cli-*')
        Assert-Equal $activeWorkspaces.Count 1 'active test produced one staging workspace'
        $activeWorkspacePath = $activeWorkspaces[0].FullName
        $concurrentCheck = Invoke-FeatherCli -Arguments @('check', 'recovery_server.goose', '--cc', $Cc) -WorkingDirectory $recoveryDir
        Assert-Equal $concurrentCheck.ExitCode 0 "check alongside active run failed: $($concurrentCheck.Output)"
        Assert-True (Test-Path -LiteralPath $activeWorkspacePath -PathType Container) 'active workspace of another process preserved'
        Assert-True (Test-Path -LiteralPath (Join-Path $activeWorkspacePath '.feather-cli-owner.json') -PathType Leaf) 'active workspace owner metadata preserved'
        $workspacesAfterCheck = @(Get-ChildItem -LiteralPath $recoveryDir -Force -Directory -Filter '.feather-cli-*')
        Assert-Equal $workspacesAfterCheck.Count 1 'concurrent check cleans only its own workspace'
        foreach ($appProcess in @(Get-RunningFeatherApps)) { Stop-Process -Id $appProcess.ProcessId -Force -ErrorAction SilentlyContinue }
        Wait-ForNoFeatherApps
        $exited = $recoveryProc2.WaitForExit(20000)
        Assert-True $exited 'active run CLI exits after application termination'
        Assert-DirectoryNames -Directory $recoveryDir -Expected @('recovery_server.goose') -Message 'active run cleans its workspace after termination'
    } finally {
        Stop-ProcessSafe -Process $recoveryProc2
        foreach ($appProcess in @(Get-RunningFeatherApps)) { Stop-Process -Id $appProcess.ProcessId -Force -ErrorAction SilentlyContinue }
        Wait-ForNoFeatherApps -TimeoutMs 5000
    }
    Write-Output 'PASS stale workspace recovery cleans dead workspaces and preserves active workspaces'

    Write-Output '--- cleanup failure preserves compiler exit code ---'
    $cleanupFailDir = New-CaseDirectory 'cleanup-failure'
    [void](Write-AppSource -Directory $cleanupFailDir -FileName 'cleanup_fail.goose' -Body $nonserverBody)
    $fakeCleanupSource = Join-Path $cleanupFailDir 'fake_cleanup_goose.c'
    [System.IO.File]::WriteAllText($fakeCleanupSource, @'
#include <stdio.h>
#include <string.h>
#include <windows.h>
int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "version") == 0) {
        puts("goose v2026.6 (runtime fake)");
        return 0;
    }
    if (argc > 1 && strcmp(argv[1], "check") == 0) {
        Sleep(3000);
        fprintf(stderr, "fake check failure\n");
        return 7;
    }
    return 1;
}
'@, [System.Text.UTF8Encoding]::new($false))
    $fakeCleanupExe = Join-Path $cleanupFailDir 'fake_cleanup_goose.exe'
    & $Cc -o $fakeCleanupExe $fakeCleanupSource 2>&1 | Out-String | ForEach-Object { if ($_.Trim()) { Write-Output $_ } }
    Assert-Equal $LASTEXITCODE 0 'fake Goose for cleanup failure compile'
    $cleanupFailOut = Join-Path $tempRoot 'cleanup-fail-out.txt'
    $cleanupFailErr = Join-Path $tempRoot 'cleanup-fail-err.txt'
    $cleanupFailProc = Start-FeatherBackground -Arguments @('check', 'cleanup_fail.goose', '--goose', $fakeCleanupExe) -WorkingDirectory $cleanupFailDir -StdOutFile $cleanupFailOut -StdErrFile $cleanupFailErr
    $lockStream = $null
    try {
        $generatedFile = $null
        for ($i = 0; $i -lt 120; $i++) {
            $workspaces = @(Get-ChildItem -LiteralPath $cleanupFailDir -Force -Directory -Filter '.feather-cli-*' -ErrorAction SilentlyContinue)
            if ($workspaces.Count -gt 0) {
                $candidate = @(Get-ChildItem -LiteralPath $workspaces[0].FullName -Force -File -Filter '*.generated.goose' -ErrorAction SilentlyContinue | Select-Object -First 1)
                if ($candidate.Count -gt 0) {
                    $generatedFile = $candidate[0].FullName
                    break
                }
            }
            Start-Sleep -Milliseconds 50
        }
        Assert-True ($null -ne $generatedFile) 'staging generated root appeared before cleanup lock'
        $lockStream = [System.IO.File]::Open($generatedFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        $exited = $cleanupFailProc.WaitForExit(20000)
        Assert-True $exited 'CLI exits despite cleanup failure'
        Assert-Equal $cleanupFailProc.ExitCode 7 'Goose compiler exit code preserved when cleanup fails'
        $cleanupFailOutText = [System.IO.File]::ReadAllText($cleanupFailOut)
        $cleanupFailErrText = [System.IO.File]::ReadAllText($cleanupFailErr)
        Assert-Match $cleanupFailOutText 'Goose compiler: failed \(exit code 7\)' 'compiler failure still reported'
        Assert-Match $cleanupFailOutText 'Cleanup: failed' 'cleanup failure reported'
        Assert-Match $cleanupFailErrText 'cleanup failed' 'cleanup error detail forwarded'
        Assert-Match $cleanupFailErrText 'fake check failure' 'compiler stderr preserved'
        Assert-True (@(Get-ChildItem -LiteralPath $cleanupFailDir -Force -Directory -Filter '.feather-cli-*').Count -eq 1) 'locked stale workspace remains until lock releases'
        $lockStream.Dispose()
        $lockStream = $null
        $cleanupRecovery = Invoke-FeatherCli -Arguments @('check', 'cleanup_fail.goose', '--cc', $Cc) -WorkingDirectory $cleanupFailDir
        Assert-Equal $cleanupRecovery.ExitCode 0 "check after cleanup-failure recovery failed: $($cleanupRecovery.Output)"
        Assert-DirectoryNames -Directory $cleanupFailDir -Expected @('cleanup_fail.goose', 'fake_cleanup_goose.c', 'fake_cleanup_goose.exe') -Message 'stale workspace from cleanup failure removed on next invocation'
    } finally {
        if ($null -ne $lockStream) { $lockStream.Dispose() }
        Stop-ProcessSafe -Process $cleanupFailProc
    }
    Write-Output 'PASS cleanup failure preserves compiler exit code and stale workspace recovers'

    Write-Output '--- paths with spaces ---'
    $spacesDir = New-CaseDirectory 'project with spaces'
    $spacesSource = Write-AppSource -Directory $spacesDir -FileName 'my app.goose' -Body $nonserverBody
    $spacesCheck = Invoke-FeatherCli -Arguments @('check', 'my app.goose', '--cc', $Cc) -WorkingDirectory $spacesDir
    Assert-Equal $spacesCheck.ExitCode 0 "paths with spaces check failed: $($spacesCheck.Output)"
    $spacesBuild = Invoke-FeatherCli -Arguments @('build', 'my app.goose', '--cc', $Cc, '--out', 'out dir\my app.exe') -WorkingDirectory $spacesDir
    Assert-Equal $spacesBuild.ExitCode 0 "paths with spaces build failed: $($spacesBuild.Output)"
    $spacesExe = Join-Path $spacesDir 'out dir\my app.exe'
    Assert-True (Test-Path -LiteralPath $spacesExe -PathType Leaf) 'paths with spaces executable exists'
    Assert-Match (Invoke-Executable -Path $spacesExe -WorkingDirectory $spacesDir).Output 'built-app-ok' 'paths with spaces executable runs'
    $spacesRun = Invoke-FeatherCliSeparate -Arguments @('run', 'my app.goose', '--cc', $Cc) -WorkingDirectory $spacesDir
    Assert-Equal $spacesRun.ExitCode 0 "paths with spaces run failed: $($spacesRun.StdErr)"
    Assert-Match $spacesRun.StdOut 'built-app-ok' 'paths with spaces run executes'
    Assert-DirectoryNames -Directory $spacesDir -Expected @('my app.goose', 'out dir') -Message 'paths with spaces cleans artifacts'
    Write-Output 'PASS paths with spaces work across check/build/run'

    Write-Output '--- concurrent builds ---'
    $concurrentRoot = New-CaseDirectory 'concurrent'
    $concurrentA = New-CaseDirectory 'concurrent\app a'
    $concurrentB = New-CaseDirectory 'concurrent\app b'
    $bodyA = $nonserverBody.Replace('built-app-ok', 'concurrent-a-ok')
    $bodyB = $nonserverBody.Replace('built-app-ok', 'concurrent-b-ok')
    [void](Write-AppSource -Directory $concurrentA -FileName 'alpha.goose' -Body $bodyA)
    [void](Write-AppSource -Directory $concurrentB -FileName 'beta.goose' -Body $bodyB)
    $outA = Join-Path $tempRoot 'concurrent-a-out.txt'
    $errA = Join-Path $tempRoot 'concurrent-a-err.txt'
    $outB = Join-Path $tempRoot 'concurrent-b-out.txt'
    $errB = Join-Path $tempRoot 'concurrent-b-err.txt'
    $procA = Start-FeatherBackground -Arguments @('build', 'alpha.goose', '--cc', $Cc) -WorkingDirectory $concurrentA -StdOutFile $outA -StdErrFile $errA
    $procB = Start-FeatherBackground -Arguments @('build', 'beta.goose', '--cc', $Cc) -WorkingDirectory $concurrentB -StdOutFile $outB -StdErrFile $errB
    $exitedA = $procA.WaitForExit(120000)
    $exitedB = $procB.WaitForExit(120000)
    Assert-True $exitedA "concurrent build A did not finish: $([System.IO.File]::ReadAllText($errA))"
    Assert-True $exitedB "concurrent build B did not finish: $([System.IO.File]::ReadAllText($errB))"
    Assert-Equal $procA.ExitCode 0 "concurrent build A failed: $([System.IO.File]::ReadAllText($outA)) $([System.IO.File]::ReadAllText($errA))"
    Assert-Equal $procB.ExitCode 0 "concurrent build B failed: $([System.IO.File]::ReadAllText($outB)) $([System.IO.File]::ReadAllText($errB))"
    Assert-Match (Invoke-Executable -Path (Join-Path $concurrentA 'alpha.exe') -WorkingDirectory $concurrentA).Output 'concurrent-a-ok' 'concurrent build A executable runs'
    Assert-Match (Invoke-Executable -Path (Join-Path $concurrentB 'beta.exe') -WorkingDirectory $concurrentB).Output 'concurrent-b-ok' 'concurrent build B executable runs'
    Assert-DirectoryNames -Directory $concurrentA -Expected @('alpha.goose', 'alpha.exe') -Message 'concurrent build A cleans artifacts'
    Assert-DirectoryNames -Directory $concurrentB -Expected @('beta.goose', 'beta.exe') -Message 'concurrent build B cleans artifacts'
    Write-Output 'PASS two independent builds run concurrently without collisions'

    Write-Output '--- installation ---'
    $insideDestination = Join-Path $cliRoot ('.bad-install-' + [System.Guid]::NewGuid().ToString('N'))
    & pwsh -NoProfile -File $installScript -Destination $insideDestination 2>&1 | Out-String | ForEach-Object { if ($_.Trim()) { Write-Output $_ } }
    Assert-True ($LASTEXITCODE -ne 0) 'install into repository tools directory rejected'
    Assert-True (-not (Test-Path -LiteralPath $insideDestination)) 'rejected install creates no destination'

    $externalInstall = Join-Path ([System.IO.Path]::GetTempPath()) ('feather cli install ' + [System.Guid]::NewGuid().ToString('N'))
    $externalProject = Join-Path ([System.IO.Path]::GetTempPath()) ('feather app with spaces ' + [System.Guid]::NewGuid().ToString('N'))
    try {
        & pwsh -NoProfile -File $installScript -Destination $externalInstall 2>&1 | Out-String | ForEach-Object { if ($_.Trim()) { Write-Output $_ } }
        Assert-Equal $LASTEXITCODE 0 'external install script exit code'
        $installedShim = Join-Path $externalInstall 'bin\feather.cmd'
        Assert-True (Test-Path -LiteralPath $installedShim -PathType Leaf) 'installed feather shim exists'
        Assert-True (Test-Path -LiteralPath (Join-Path $externalInstall 'tools\feather-cli\src\FeatherCli.psm1') -PathType Leaf) 'installed CLI module exists'
        Assert-True (Test-Path -LiteralPath (Join-Path $externalInstall 'tools\feather-generator\src\FeatherGenerator.psm1') -PathType Leaf) 'installed generator module exists'

        [void][System.IO.Directory]::CreateDirectory($externalProject)
        Copy-Item -LiteralPath (Join-Path $repoRoot 'src') -Destination (Join-Path $externalProject 'feather') -Recurse
        $externalSource = Join-Path $externalProject 'my app.goose'
        [System.IO.File]::WriteAllText($externalSource, "import feather from `"./feather`";`n`n" + $nonserverBody, [System.Text.UTF8Encoding]::new($false))
        Push-Location -LiteralPath $externalProject
        try {
            $installedVersion = (& $installedShim --version 2>&1 | Out-String)
            Assert-Equal $LASTEXITCODE 0 "installed shim version failed: $installedVersion"
            Assert-Match $installedVersion 'feather 0\.17\.0' 'installed shim version output'
            $installedCheck = (& $installedShim check 'my app.goose' --cc $Cc 2>&1 | Out-String)
            Assert-Equal $LASTEXITCODE 0 "installed shim check failed: $installedCheck"
            Assert-Match $installedCheck 'Check passed\.' 'installed shim runs check independently of repository tools'
            $installedBuild = (& $installedShim build 'my app.goose' --cc $Cc 2>&1 | Out-String)
            Assert-Equal $LASTEXITCODE 0 "installed shim build failed: $installedBuild"
            Assert-Match $installedBuild 'Build successful\.' 'installed shim build succeeds'
            $installedExe = Join-Path $externalProject 'my app.exe'
            Assert-True (Test-Path -LiteralPath $installedExe -PathType Leaf) 'installed shim build produces executable'
            Assert-Match (Invoke-Executable -Path $installedExe -WorkingDirectory $externalProject).Output 'built-app-ok' 'installed shim built executable runs'
            $installedRun = (& $installedShim run 'my app.goose' --cc $Cc 2>&1 | Out-String)
            Assert-Equal $LASTEXITCODE 0 "installed shim run failed: $installedRun"
            Assert-Match $installedRun 'built-app-ok' 'installed shim run executes application'

            $bareSource = Join-Path $externalProject 'bare.goose'
            [System.IO.File]::WriteAllText($bareSource, @'
import feather;
fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("bare");
}
fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.listen(70000);
}
'@, [System.Text.UTF8Encoding]::new($false))
            $bareResult = (& $installedShim check 'bare.goose' --cc $Cc 2>&1 | Out-String)
            Assert-True ($LASTEXITCODE -ne 0) 'bare import feather fails with Goose v2026.6'
            Assert-Match $bareResult 'cannot find the module feather' 'bare import error names missing module'
            Assert-Match $bareResult 'feather\.goose' 'bare import error lists searched locations'
        } finally {
            Pop-Location
        }
        $externalNames = @(Get-ChildItem -LiteralPath $externalProject -Force | ForEach-Object { $_.Name } | Sort-Object)
        $expectedExternalNames = @('bare.goose', 'feather', 'my app.exe', 'my app.goose') | Sort-Object
        Assert-Equal ($externalNames -join '|') ($expectedExternalNames -join '|') 'external installed project leaves only source package and executable'
    } finally {
        if (Test-Path -LiteralPath $externalInstall) { Remove-Item -LiteralPath $externalInstall -Recurse -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $externalProject) { Remove-Item -LiteralPath $externalProject -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Write-Output 'PASS installation outside repository works; bare import remains unsupported and clear'

    Write-Output '--- final cleanup check ---'
    $leftoverWorkspaces = @(Get-ChildItem -LiteralPath $tempRoot -Recurse -Force -Directory -Filter '.feather-cli-*' -ErrorAction SilentlyContinue)
    Assert-Equal $leftoverWorkspaces.Count 0 'no staging workspaces remain'
    $leftoverTemp = @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Directory -Filter 'feather-cli-*' -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notin $tempBefore })
    Assert-Equal $leftoverTemp.Count 0 'no temporary executable directories remain'
    Write-Output 'PASS no temporary workspaces or executables remain'

    Write-Output 'All Feather CLI integration tests passed.'
} finally {
    foreach ($process in $script:ActiveProcesses) {
        Stop-ProcessSafe -Process $process
    }
    $tempPrefix = Join-Path ([System.IO.Path]::GetTempPath()) 'feather-cli-'
    Get-CimInstance Win32_Process -Filter "Name='app.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($tempPrefix, [System.StringComparison]::OrdinalIgnoreCase) } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
