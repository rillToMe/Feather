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

$featherCmd = Join-Path $PSScriptRoot '..\feather.cmd'
$examplesDir = Join-Path $PSScriptRoot '..\examples'
$goose = (Get-Command goose).Source
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$tempRoot = Join-Path $repoRoot ('tools\feather-generator\.integration-tmp-' + [System.Guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($tempRoot)
$serverProcess = $null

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

function Invoke-ProcessCached {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$Arguments = @(),
        [Parameter(Mandatory)][string]$WorkingDirectory
    )
    Push-Location -LiteralPath $WorkingDirectory
    try {
        $output = (& $FilePath @Arguments 2>&1 | Out-String)
        $exitCode = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    return [pscustomobject]@{ ExitCode = $exitCode; Output = $output }
}

function Invoke-FeatherGenerateCli {
    param([string[]]$Arguments, [string]$WorkingDirectory)
    return Invoke-ProcessCached -FilePath $featherCmd -Arguments $Arguments -WorkingDirectory $WorkingDirectory
}

function Invoke-Goose {
    param([string[]]$Arguments, [string]$WorkingDirectory)
    return Invoke-ProcessCached -FilePath $goose -Arguments $Arguments -WorkingDirectory $WorkingDirectory
}

function Write-TempSource {
    param([string]$FileName, [string]$Content)
    $path = Join-Path $tempRoot $FileName
    $parent = Split-Path $path -Parent
    if (-not (Test-Path -LiteralPath $parent)) {
        [void][System.IO.Directory]::CreateDirectory($parent)
    }
    [System.IO.File]::WriteAllText($path, $Content, [System.Text.UTF8Encoding]::new($false))
    return $path
}

try {
    $basicPath = Join-Path $tempRoot 'basic_app.goose'
    [System.IO.File]::Copy((Join-Path $examplesDir 'basic_app.goose'), $basicPath)
    $basicHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $basicPath).Hash
    $basicGenerate = Invoke-FeatherGenerateCli -Arguments @('generate', 'basic_app.goose') -WorkingDirectory $tempRoot
    Assert-Equal $basicGenerate.ExitCode 0 "basic generate failed: $($basicGenerate.Output)"
    Assert-Match $basicGenerate.Output 'Feather Generator' 'CLI title printed'
    Assert-Match $basicGenerate.Output 'Routes discovered: 5' 'basic route count printed'
    Assert-Match $basicGenerate.Output 'Handlers generated: 3' 'basic handler count printed'
    Assert-Match $basicGenerate.Output 'Middleware generated: 0' 'basic middleware count printed'
    Assert-Equal (Get-FileHash -Algorithm SHA256 -LiteralPath $basicPath).Hash $basicHash 'basic input source unchanged'
    $basicGenerated = Join-Path $tempRoot 'basic_app.generated.goose'
    $basicModule = Join-Path $tempRoot 'basic_app_generated\dispatchers.goose'
    Assert-True (Test-Path -LiteralPath $basicGenerated) 'basic generated root exists'
    Assert-True (Test-Path -LiteralPath $basicModule) 'basic generated module exists'
    Assert-Match ([System.IO.File]::ReadAllText($basicModule)) 'enum Handlers \{\s+Handler0,\s+Handler1,\s+Handler2\s+\}' 'basic handlers deduplicated deterministically'
    $basicCheck = Invoke-Goose -Arguments @('check', 'basic_app.generated.goose') -WorkingDirectory $tempRoot
    Assert-Equal $basicCheck.ExitCode 0 "goose check failed: $($basicCheck.Output)"
    $basicBuild = Invoke-Goose -Arguments @('build', 'basic_app.generated.goose', '--cc', $Cc, '-o', 'basic_app_built.exe') -WorkingDirectory $tempRoot
    Assert-Equal $basicBuild.ExitCode 0 "goose build failed: $($basicBuild.Output)"
    Assert-True (Test-Path -LiteralPath (Join-Path $tempRoot 'basic_app_built.exe')) 'basic generated executable built'
    Write-Output 'PASS basic generated application check and build'

    $crossGenerate = Invoke-FeatherGenerateCli -Arguments @('generate', 'basic_app.goose', '--out', 'nested-output/basic.generated.goose') -WorkingDirectory $tempRoot
    Assert-Equal $crossGenerate.ExitCode 0 "cross-directory generate failed: $($crossGenerate.Output)"
    $crossRoot = Join-Path $tempRoot 'nested-output\basic.generated.goose'
    Assert-True (Test-Path -LiteralPath $crossRoot) 'cross-directory generated root exists'
    Assert-True (Test-Path -LiteralPath (Join-Path $tempRoot 'nested-output\basic_generated\dispatchers.goose')) 'cross-directory generated module exists'
    $crossCheck = Invoke-Goose -Arguments @('check', 'nested-output/basic.generated.goose') -WorkingDirectory $tempRoot
    Assert-Equal $crossCheck.ExitCode 0 "cross-directory goose check failed: $($crossCheck.Output)"
    Write-Output 'PASS cross-directory output with rewritten package import'

    $runSource = @"
import feather from "../../../src";
import std;

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Home");
}

fn AboutHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("About");
}

fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.get("/about", AboutHandler);
    app.get("/repeat", HomeHandler);
    app.head("/health", HomeHandler);
    print("before-listen\n");
    app.listen(70000);
}
"@
    [void](Write-TempSource -FileName 'run_app.goose' -Content $runSource)
    $runGenerate = Invoke-FeatherGenerateCli -Arguments @('generate', 'run_app.goose') -WorkingDirectory $tempRoot
    Assert-Equal $runGenerate.ExitCode 0 "run app generate failed: $($runGenerate.Output)"
    Assert-Match $runGenerate.Output 'Routes discovered: 4' 'run app route count'
    $runGenerated = Join-Path $tempRoot 'run_app.generated.goose'
    $runCheck = Invoke-Goose -Arguments @('check', 'run_app.generated.goose') -WorkingDirectory $tempRoot
    Assert-Equal $runCheck.ExitCode 0 "run app goose check failed: $($runCheck.Output)"
    $runResult = Invoke-Goose -Arguments @('run', 'run_app.generated.goose', '--cc', $Cc) -WorkingDirectory $tempRoot
    Assert-Equal $runResult.ExitCode 0 "run app goose run failed: $($runResult.Output)"
    Assert-Match $runResult.Output 'before-listen' 'goose run executed generated application'
    Write-Output 'PASS generated application goose run'

    $serverSource = @"
import feather from "../../../src";

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Hello, World!");
}

fn AboutHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Welcome to Feather!");
}

fn GreetHandler(req: feather::Request&, res: feather::Response&) {
    var body: u8[..128] = [];
    body.append("Hello, ");
    body.append(req.param("name"));
    res.status(200);
    res.content_type("text/plain");
    res.send(body);
}

fn LoggerMiddleware(
    phase: MiddlewarePhase,
    request: HttpRequest&,
    response: HttpResponse&
) -> MiddlewareAction {
    if phase == MiddlewarePhase.Before {
        set_header(response, "X-Logged", "yes");
    }
    return MiddlewareAction.Continue;
}

fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.get("/about", AboutHandler);
    app.get("/hello/:name", GreetHandler);
    app.get("/reuse", HomeHandler);
    app.use(LoggerMiddleware);
    app.listen(18085);
}
"@
    [void](Write-TempSource -FileName 'server_app.goose' -Content $serverSource)
    $serverGenerate = Invoke-FeatherGenerateCli -Arguments @('generate', 'server_app.goose') -WorkingDirectory $tempRoot
    Assert-Equal $serverGenerate.ExitCode 0 "server generate failed: $($serverGenerate.Output)"
    Assert-Match $serverGenerate.Output 'Routes discovered: 4' 'server route count'
    Assert-Match $serverGenerate.Output 'Handlers generated: 3' 'server handler count'
    Assert-Match $serverGenerate.Output 'Middleware generated: 1' 'server middleware count'
    $serverGenerated = Join-Path $tempRoot 'server_app.generated.goose'
    $serverCheck = Invoke-Goose -Arguments @('check', 'server_app.generated.goose') -WorkingDirectory $tempRoot
    Assert-Equal $serverCheck.ExitCode 0 "server goose check failed: $($serverCheck.Output)"
    $serverBuild = Invoke-Goose -Arguments @('build', 'server_app.generated.goose', '--cc', $Cc, '-o', 'server_app.exe') -WorkingDirectory $tempRoot
    Assert-Equal $serverBuild.ExitCode 0 "server goose build failed: $($serverBuild.Output)"
    $serverExe = Join-Path $tempRoot 'server_app.exe'
    Assert-True (Test-Path -LiteralPath $serverExe) 'server executable exists'

    $serverProcess = Start-Process -FilePath $serverExe -WorkingDirectory $tempRoot -PassThru -WindowStyle Hidden
    try {
        $ready = $false
        for ($i = 0; $i -lt 60; $i++) {
            if ($serverProcess.HasExited) {
                throw "Generated server exited with code $($serverProcess.ExitCode)"
            }
            curl.exe -sS --max-time 1 'http://127.0.0.1:18085/' 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $ready = $true
                break
            }
            Start-Sleep -Milliseconds 100
        }
        Assert-True $ready 'generated server became ready on port 18085'

        $homeResponse = (curl.exe -sS -i 'http://127.0.0.1:18085/' | Out-String)
        Assert-Match $homeResponse 'HTTP/1\.1 200 OK' 'GET / status'
        Assert-Match $homeResponse 'Content-Type: text/plain' 'GET / content type'
        Assert-Match $homeResponse 'X-Logged: yes' 'GET / middleware header'
        Assert-Match $homeResponse "`r?`n`r?`nHello, World!" 'GET / body'

        $about = (curl.exe -sS -i 'http://127.0.0.1:18085/about' | Out-String)
        Assert-Match $about "`r?`n`r?`nWelcome to Feather!" 'GET /about body'

        $greet = (curl.exe -sS -i 'http://127.0.0.1:18085/hello/Ada%20Lovelace' | Out-String)
        Assert-Match $greet "`r?`n`r?`nHello, Ada Lovelace" 'GET /hello/:name facade param body'

        $reuse = (curl.exe -sS -i 'http://127.0.0.1:18085/reuse' | Out-String)
        Assert-Match $reuse "`r?`n`r?`nHello, World!" 'reused handler route body'

        $head = (curl.exe -sS -I 'http://127.0.0.1:18085/' | Out-String)
        Assert-Match $head 'HTTP/1\.1 200 OK' 'HEAD / status'
        Write-Output 'PASS generated server curl integration'
    } finally {
        if ($null -ne $serverProcess -and -not $serverProcess.HasExited) {
            Stop-Process -Id $serverProcess.Id -Force -ErrorAction SilentlyContinue
        }
        $serverProcess = $null
    }

    foreach ($name in @('sidecar_app.goose', 'sidecar_app.build', 'sidecar_helper.c')) {
        [System.IO.File]::Copy((Join-Path $examplesDir $name), (Join-Path $tempRoot $name))
    }
    $sidecarInput = Join-Path $tempRoot 'sidecar_app.build'
    $sidecarHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $sidecarInput).Hash
    $sidecarGenerate = Invoke-FeatherGenerateCli -Arguments @('generate', 'sidecar_app.goose') -WorkingDirectory $tempRoot
    Assert-Equal $sidecarGenerate.ExitCode 0 "sidecar generate failed: $($sidecarGenerate.Output)"
    Assert-Match $sidecarGenerate.Output 'Generated sidecar: sidecar_app\.generated\.build' 'sidecar output reported'
    Assert-Equal (Get-FileHash -Algorithm SHA256 -LiteralPath $sidecarInput).Hash $sidecarHash 'original sidecar unchanged'
    $generatedSidecar = Join-Path $tempRoot 'sidecar_app.generated.build'
    Assert-True (Test-Path -LiteralPath $generatedSidecar) 'generated sidecar exists'
    $sidecarText = [System.IO.File]::ReadAllText($generatedSidecar)
    Assert-Match $sidecarText 'c_sources = \["sidecar_helper\.c"\];' 'sidecar c_sources preserved'
    Assert-Match $sidecarText 'c_flags_cc = \["-DFEATHER_SIDECAR_TEST=1"\];' 'sidecar compile flags preserved'
    Assert-Match $sidecarText 'c_libs_windows = \["ws2_32"\];' 'sidecar linker flags preserved'
    Assert-Match $sidecarText 'output = "sidecar_app_built";' 'sidecar output setting preserved'
    $sidecarCheck = Invoke-Goose -Arguments @('check', 'sidecar_app.generated.goose') -WorkingDirectory $tempRoot
    Assert-Equal $sidecarCheck.ExitCode 0 "sidecar goose check failed: $($sidecarCheck.Output)"
    $sidecarBuild = Invoke-Goose -Arguments @('build', 'sidecar_app.generated.goose', '--cc', $Cc) -WorkingDirectory $tempRoot
    Assert-Equal $sidecarBuild.ExitCode 0 "sidecar goose build failed: $($sidecarBuild.Output)"
    $sidecarExe = Join-Path $tempRoot 'sidecar_app_built.exe'
    Assert-True (Test-Path -LiteralPath $sidecarExe) 'sidecar output executable name preserved'
    $sidecarRun = Invoke-ProcessCached -FilePath $sidecarExe -Arguments @() -WorkingDirectory $tempRoot
    Assert-Equal $sidecarRun.ExitCode 0 "sidecar executable run failed: $($sidecarRun.Output)"
    Assert-Match $sidecarRun.Output '42 1' 'sidecar C and generated routes ran'
    Write-Output 'PASS generated application .build sidecar integration'

    $listenConfigSource = @"
import feather from "../../../src";
import std;

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Home");
}

fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    var config = default_server_config();
    config.port = 70000;
    var error: i64 = 0;
    app.listen_config(config, error);
    print("listen_error=", error, "\n");
}
"@
    [void](Write-TempSource -FileName 'listen_config_app.goose' -Content $listenConfigSource)
    $listenGenerate = Invoke-FeatherGenerateCli -Arguments @('generate', 'listen_config_app.goose') -WorkingDirectory $tempRoot
    Assert-Equal $listenGenerate.ExitCode 0 "listen_config generate failed: $($listenGenerate.Output)"
    $listenGenerated = Join-Path $tempRoot 'listen_config_app.generated.goose'
    Assert-Match ([System.IO.File]::ReadAllText($listenGenerated)) 'app\.listen_config\(config, error, __feather_generated::dispatch, __feather_generated::middleware\);' 'listen_config gets generated dispatchers'
    $listenCheck = Invoke-Goose -Arguments @('check', 'listen_config_app.generated.goose') -WorkingDirectory $tempRoot
    Assert-Equal $listenCheck.ExitCode 0 "listen_config goose check failed: $($listenCheck.Output)"
    $listenRun = Invoke-Goose -Arguments @('run', 'listen_config_app.generated.goose', '--cc', $Cc) -WorkingDirectory $tempRoot
    Assert-Equal $listenRun.ExitCode 0 "listen_config goose run failed: $($listenRun.Output)"
    Assert-Match $listenRun.Output 'listen_error=-9' 'invalid configuration error propagates through generated listen_config'
    Write-Output 'PASS generated listen_config application check and run'

    $badSource = @"
import feather from "../../../src";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let path = "/bad";
    let app = feather::create();
    app.get(path, HomeHandler);
    app.listen(18085);
}
"@
    [void](Write-TempSource -FileName 'bad_app.goose' -Content $badSource)
    $badGenerate = Invoke-FeatherGenerateCli -Arguments @('generate', 'bad_app.goose') -WorkingDirectory $tempRoot
    Assert-True ($badGenerate.ExitCode -ne 0) 'CLI returned nonzero on generator error'
    Assert-Match $badGenerate.Output 'bad_app\.goose:6:13: dynamic route paths are not supported yet' 'CLI diagnostic includes original path, line, and column'
    Assert-Match $badGenerate.Output 'Reason: route path must be one string literal\.' 'CLI diagnostic includes reason'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $tempRoot 'bad_app.generated.goose'))) 'failed generation leaves no generated root'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $tempRoot 'bad_app_generated'))) 'failed generation leaves no generated module directory'
    Write-Output 'PASS CLI diagnostics and failure cleanup'

    Write-Output 'All generator integration tests passed.'
} finally {
    if ($null -ne $serverProcess -and -not $serverProcess.HasExited) {
        Stop-Process -Id $serverProcess.Id -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
