$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\src\FeatherGenerator.psm1') -Force

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$tempRoot = Join-Path $repoRoot ('.feather-generator-tests-' + [System.Guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($tempRoot)
$script:Passed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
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
        throw "Assertion failed: $Message`nPattern: $Pattern"
    }
}

function Assert-Throws {
    param([scriptblock]$ScriptBlock, [string]$Pattern, [string]$Message)
    $threw = $false
    $exceptionMessage = ''
    try {
        & $ScriptBlock | Out-Null
    } catch {
        $threw = $true
        $exceptionMessage = $_.Exception.Message
    }
    if (-not $threw) {
        throw "Assertion failed: $Message (expected an exception)"
    }
    if ($Pattern -and $exceptionMessage -notmatch $Pattern) {
        throw "Assertion failed: $Message`nMessage did not match: $Pattern`nActual message: $exceptionMessage"
    }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    & $Body
    $script:Passed += 1
    Write-Output "PASS $Name"
}

function New-TestProject {
    param([string]$Name)
    $path = Join-Path $tempRoot $Name
    [void][System.IO.Directory]::CreateDirectory($path)
    return $path
}

function Get-ImportPath {
    param([string]$ProjectDirectory)
    $relative = [System.IO.Path]::GetRelativePath($ProjectDirectory, (Join-Path $repoRoot 'src'))
    return $relative.Replace('\', '/')
}

function Write-TestSource {
    param([string]$ProjectDirectory, [string]$FileName, [string]$Content)
    $path = Join-Path $ProjectDirectory $FileName
    $parent = Split-Path $path -Parent
    if (-not (Test-Path -LiteralPath $parent)) {
        [void][System.IO.Directory]::CreateDirectory($parent)
    }
    [System.IO.File]::WriteAllText($path, $Content, [System.Text.UTF8Encoding]::new($false))
    return $path
}

function Get-ProjectSource {
    param(
        [string]$ProjectDirectory,
        [string[]]$Lines
    )
    $import = Get-ImportPath -ProjectDirectory $ProjectDirectory
    $content = @("import feather from `"$import`";") + $Lines + @('')
    return ($content -join "`n")
}

function New-BasicProgram {
    param(
        [string]$ProjectDirectory,
        [string]$ExtraMain = '',
        [string]$ExtraHandlers = ''
    )
    $extra = if ($ExtraMain) { "`n$ExtraMain" } else { '' }
    $handlers = if ($ExtraHandlers) { "`n$ExtraHandlers" } else { '' }
    $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $ProjectDirectory)";
import std;

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Hello, World!");
}

fn AboutHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("About");
}
$handlers
fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.get("/about", AboutHandler);
    app.post("/submit", AboutHandler);
    app.listen(70000);
$extra
}
"@
    return $source
}

try {
    Invoke-Test 'scanner ignores comments and strings with fake routes' {
        $project = New-TestProject 'scanner_comments'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    // app.get("/comment", FakeHandler);
    /* app.post("/block", FakeHandler);
       /* nested */ app.put("/nested", FakeHandler);
    */
    let message = "app.get(\"/string\", FakeHandler);";
    let raw = """app.delete("/raw", FakeHandler);""";
    let character = 'a';
    let app = feather::create();
    app.get("/real", HomeHandler);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        Assert-Equal $result.Routes 1 'only real route discovered'
        $discovery = $result.Discovery
        Assert-Equal $discovery.Routes[0].PathToken.Text '"/real"' 'real path preserved'
        Assert-Equal $discovery.Routes[0].Handler.CallName 'HomeHandler' 'real handler discovered'
    }

    Invoke-Test 'scanner handles escaped string literals and raw strings' {
        $text = 'let a = "escaped \" quote \\";' + "`n" + 'let b = """raw " quote \n text""";'
        $tokens = @(Get-GooseTokens -Text $text -SourcePath 'escape.goose')
        $strings = @($tokens | Where-Object { $_.Kind -eq 'String' })
        Assert-Equal $strings.Count 2 'two string tokens found'
        Assert-True ($strings[0].Text.Contains('\"')) 'escaped quote preserved in token text'
        Assert-True ($strings[1].Text.StartsWith('"""')) 'raw string token marked by raw delimiters'
    }

    Invoke-Test 'scanner reports malformed strings, raw strings, and comments' {
        Assert-Throws { Get-GooseTokens -Text 'fn main() { let s = "unterminated; }' -SourcePath 'bad.goose' } 'unterminated string literal' 'unterminated string diagnostic'
        Assert-Throws { Get-GooseTokens -Text "fn main() {`n/* unterminated" -SourcePath 'bad.goose' } 'bad\.goose:2:1: unterminated block comment' 'unterminated comment position'
        Assert-Throws { Get-GooseTokens -Text 'let s = """unterminated' -SourcePath 'bad.goose' } 'unterminated raw string literal' 'unterminated raw string diagnostic'
    }

    Invoke-Test 'scanner handles nested function bodies, parentheses, and whitespace' {
        $text = "fn main() {`n  let value = (1 + (2 * 3));`n  fn nested() {`n    let x = (4 + (5));`n  }`n}"
        $tokens = @(Get-GooseTokens -Text $text -SourcePath 'nested.goose')
        $openParen = @($tokens | Where-Object { $_.Text -eq '(' }).Count
        $closeParen = @($tokens | Where-Object { $_.Text -eq ')' }).Count
        Assert-Equal $openParen $closeParen 'parentheses balanced'
        $project = New-TestProject 'whitespace_routes'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let value = (1 + (2 * 3));
    let app = feather::create ( ) ;
    app . get ( "/ws" , HomeHandler ) ;
    app . listen ( 70000 ) ;
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        Assert-Equal $result.Routes 1 'route with whitespace discovered'
        $generated = [System.IO.File]::ReadAllText($result.OutputPath)
        Assert-Match $generated 'app \. get \( "/ws" , __feather_generated::Handlers\.Handler0 \) ;' 'route handler replaced while preserving whitespace'
        Assert-Match $generated 'app \. listen \( 70000\s*,\s*__feather_generated::dispatch,\s*__feather_generated::middleware\s*\) ;' 'listen args inserted while preserving whitespace'
    }

    Invoke-Test 'discovery finds all methods, reuse, and deterministic order' {
        $project = New-TestProject 'all_methods'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn FirstHandler(req: feather::Request&, res: feather::Response&) {}
fn SecondHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    app.get("/get", FirstHandler);
    app.head("/head", SecondHandler);
    app.post("/post", FirstHandler);
    app.put("/put", SecondHandler);
    app.patch("/patch", FirstHandler);
    app.delete("/delete", SecondHandler);
    app.options("/options", FirstHandler);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        Assert-Equal $result.Routes 7 'all seven route methods discovered'
        Assert-Equal $result.Handlers 2 'reused handlers share enum variants'
        Assert-Equal $result.Middleware 0 'no middleware generated'
        $routeMethods = ($result.Discovery.Routes | ForEach-Object { $_.Method }) -join ','
        Assert-Equal $routeMethods 'get,head,post,put,patch,delete,options' 'route source order preserved'
        Assert-Equal $result.Discovery.HandlerEntries[0].VariantName 'Handler0' 'first handler variant deterministic'
        Assert-Equal $result.Discovery.HandlerEntries[0].CallName 'FirstHandler' 'first handler order'
        Assert-Equal $result.Discovery.HandlerEntries[1].VariantName 'Handler1' 'second handler variant deterministic'
        $module = [System.IO.File]::ReadAllText($result.ModulePath)
        Assert-Match $module 'enum Handlers \{\s+Handler0,\s+Handler1\s+\}' 'handler enum has one variant per unique handler'
        Assert-Match $module 'enum Middlewares \{\s+None\s+\}' 'no-middleware placeholder enum generated'
        Assert-Match $module 'return MiddlewareAction\.Continue;' 'no-middleware dispatcher continues'
    }

    Invoke-Test 'duplicate route registrations are rejected at the original location' {
        $project = New-TestProject 'duplicate_routes'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    app.get("/same", HomeHandler);
    app.get("/same", HomeHandler);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } "app\.goose:6:13: duplicate route registration" 'duplicate diagnostic at second path literal'
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } "duplicates /same registered at .*app\.goose:5:13" 'duplicate diagnostic names previous registration'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $project 'app.generated.goose'))) 'duplicate rejection leaves no generated root'
    }

    Invoke-Test 'duplicate route shapes with different parameter names are rejected; different methods are allowed' {
        $project = New-TestProject 'duplicate_shapes'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    app.get("/users/:id", HomeHandler);
    app.get("/users/:name", HomeHandler);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } "app\.goose:6:13: duplicate route registration" 'equivalent parameter shape rejected'
        $allowed = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    app.get("/users/:id", HomeHandler);
    app.post("/users/:name", HomeHandler);
    app.listen(70000);
}
"@
        $allowedPath = Write-TestSource -ProjectDirectory $project -FileName 'allowed.goose' -Content $allowed
        $result = Invoke-FeatherGenerate -InputPath $allowedPath
        Assert-Equal $result.Routes 2 'same shape with different methods is allowed'
    }

    Invoke-Test 'invalid route paths are rejected with located reasons' {
        $project = New-TestProject 'invalid_routes'
        $cases = @(
            @{ Name = 'missing_slash'; Path = 'users'; Pattern = "missing_slash\.goose:5:13: invalid route path"; Reason = "must start with '/'" },
            @{ Name = 'query_marker'; Path = '/users?active=1'; Pattern = "query_marker\.goose:5:13: invalid route path"; Reason = "cannot contain '\?'" },
            @{ Name = 'empty_segment'; Path = '/users//active'; Pattern = "empty_segment\.goose:5:13: invalid route path"; Reason = 'contains an empty segment' },
            @{ Name = 'empty_param'; Path = '/users/:'; Pattern = "empty_param\.goose:5:13: invalid route path"; Reason = 'parameter name that is not 1-32 characters' },
            @{ Name = 'bad_param_char'; Path = '/users/:user-id'; Pattern = "bad_param_char\.goose:5:13: invalid route path"; Reason = 'characters other than ASCII letters, digits' },
            @{ Name = 'duplicate_param'; Path = '/:id/:id'; Pattern = "duplicate_param\.goose:5:13: invalid route path"; Reason = "repeats parameter ':id'" },
            @{ Name = 'too_many_params'; Path = '/:a/:b/:c/:d/:e/:f/:g/:h/:i'; Pattern = "too_many_params\.goose:5:13: invalid route path"; Reason = 'has more than 8 parameters' },
            @{ Name = 'non_ascii'; Path = "/caf$([char]0x00E9)"; Pattern = "non_ascii\.goose:5:13: invalid route path"; Reason = 'printable ASCII bytes' }
        )
        foreach ($case in $cases) {
            $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    app.get("$($case.Path)", HomeHandler);
    app.listen(70000);
}
"@
            $inputPath = Write-TestSource -ProjectDirectory $project -FileName ($case.Name + '.goose') -Content $source
            Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } $case.Pattern $case.Reason
            Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } $case.Reason "invalid route reason for $($case.Name)"
        }
        $valid = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.get("/users/", HomeHandler);
    app.get("/users/:id", HomeHandler);
    app.listen(70000);
}
"@
        $validPath = Write-TestSource -ProjectDirectory $project -FileName 'valid_paths.goose' -Content $valid
        $result = Invoke-FeatherGenerate -InputPath $validPath
        Assert-Equal $result.Routes 3 'root, trailing slash, and parameter routes remain valid'
    }

    Invoke-Test 'unsupported route methods and wrong listen_config arity are rejected' {
        $project = New-TestProject 'unsupported_calls'
        $traceSource = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    app.trace("/", HomeHandler);
    app.listen(70000);
}
"@
        $tracePath = Write-TestSource -ProjectDirectory $project -FileName 'trace.goose' -Content $traceSource
        Assert-Throws { Invoke-FeatherGenerate -InputPath $tracePath } "trace\.goose:5:9: unsupported route method 'app\.trace'" 'trace route rejected with source location'
        $listenSource = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    var config = default_server_config();
    app.listen_config(config);
}
"@
        $listenPath = Write-TestSource -ProjectDirectory $project -FileName 'bad_listen_config.goose' -Content $listenSource
        Assert-Throws { Invoke-FeatherGenerate -InputPath $listenPath } "bad_listen_config\.goose:7:5: unsupported app\.listen_config call" 'listen_config arity diagnostic'
        Assert-Throws { Invoke-FeatherGenerate -InputPath $listenPath } 'use app\.listen_config\(config, error\)' 'listen_config suggestion included'
    }

    Invoke-Test 'listen_config call gets dispatcher arguments injected' {
        $project = New-TestProject 'listen_config'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    var config = default_server_config();
    var error: i64 = 0;
    app.listen_config(config, error);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        Assert-Equal $result.Routes 1 'route discovered alongside listen_config'
        $generatedRoot = [System.IO.File]::ReadAllText($result.OutputPath)
        Assert-Match $generatedRoot 'app\.listen_config\(config, error, __feather_generated::dispatch, __feather_generated::middleware\);' 'listen_config transformed with dispatchers'
    }

    Invoke-Test 'namespace-qualified handler from local module is resolved and emitted' {
        $project = New-TestProject 'namespace_handler'
        $moduleSource = @'
namespace handlers;

fn Home(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Namespaced");
}
'@
        [void](Write-TestSource -ProjectDirectory $project -FileName 'handlers.goose' -Content $moduleSource)
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
import handlers;

fn main() {
    let app = feather::create();
    app.get("/", handlers::Home);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        Assert-Equal $result.Routes 1 'qualified route discovered'
        Assert-Equal $result.Discovery.Routes[0].Handler.CallName 'handlers::Home' 'qualified handler preserved'
        $generatedModule = [System.IO.File]::ReadAllText($result.ModulePath)
        Assert-Match $generatedModule 'handlers::Home\(req, res\);' 'qualified handler call emitted in dispatcher'
    }

    Invoke-Test 'middleware registration generates enum and named dispatcher' {
        $project = New-TestProject 'middleware'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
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
    app.use(LoggerMiddleware);
    app.get("/", HomeHandler);
    app.use(LoggerMiddleware);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        Assert-Equal $result.Middleware 1 'duplicate middleware reference shares variant'
        $generatedRoot = [System.IO.File]::ReadAllText($result.OutputPath)
        Assert-Match $generatedRoot 'app\.use\(__feather_generated::Middlewares\.Middleware0\);' 'middleware registration transformed'
        $generatedModule = [System.IO.File]::ReadAllText($result.ModulePath)
        Assert-Match $generatedModule 'enum Middlewares \{\s+Middleware0\s+\}' 'middleware enum generated'
        Assert-Match $generatedModule 'return LoggerMiddleware\(phase, request, response\);' 'middleware dispatcher calls named middleware'
        Assert-Match $generatedModule 'return MiddlewareAction\.Continue;' 'middleware dispatcher falls through to continue'
    }

    Invoke-Test 'missing handler declaration is rejected at the original location' {
        $project = New-TestProject 'missing_handler'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn main() {
    let app = feather::create();
    app.get("/", MissingHandler);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } "app\.goose:4:18: handler 'MissingHandler' is not declared" 'missing handler diagnostic with line and column'
    }

    Invoke-Test 'duplicate handler declarations are rejected as ambiguous' {
        $project = New-TestProject 'ambiguous_handler'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn HomeHandler(req: feather::Request&) {}
fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } "app\.goose:6:18: ambiguous handler 'HomeHandler'" 'ambiguous handler diagnostic'
    }

    Invoke-Test 'dynamic route path is rejected' {
        $project = New-TestProject 'dynamic_path'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let path = "/x";
    let app = feather::create();
    app.get(path, HomeHandler);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } "app\.goose:6:13: dynamic route paths are not supported yet" 'dynamic path diagnostic at path argument'
    }

    Invoke-Test 'multiple application instances are rejected' {
        $project = New-TestProject 'multiple_apps'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    let second = feather::create();
    app.get("/", HomeHandler);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } "app\.goose:5:5: multiple application instances are not supported" 'multiple app diagnostic at second binding'
    }

    Invoke-Test 'application aliases are rejected' {
        $project = New-TestProject 'app_alias'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    let other = app;
    app.get("/", HomeHandler);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } "app\.goose:5:5: application aliases are not supported" 'application alias diagnostic'
    }

    Invoke-Test 'route registration outside main is rejected' {
        $project = New-TestProject 'outside_main'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn Helper() {
    app.get("/outside", HomeHandler);
}
fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } "app\.goose:4:5: route registrations outside main are not supported" 'route outside main diagnostic'
    }

    Invoke-Test 'route registration nested in main is rejected' {
        $project = New-TestProject 'nested_route'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    if true {
        app.get("/nested", HomeHandler);
    }
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } "app\.goose:6:9: route registrations must be direct statements in main" 'nested route diagnostic'
    }

    Invoke-Test 'handler call expression is rejected' {
        $project = New-TestProject 'handler_call'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    let app = feather::create();
    app.get("/", HomeHandler());
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath } 'handler must be a named function identifier' 'handler call expression diagnostic'
    }

    Invoke-Test 'full generation transforms root and preserves original source' {
        $project = New-TestProject 'full_generation'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
import std;

// app.get("/comment", FakeHandler);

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

fn LoggerMiddleware(
    phase: MiddlewarePhase,
    request: HttpRequest&,
    response: HttpResponse&
) -> MiddlewareAction {
    return MiddlewareAction.Continue;
}

fn main() {
    let message = "app.listen(9999)";
    let app = feather::create();
    app.get("/", HomeHandler);
    app.get("/about", AboutHandler);
    app.get("/repeat", HomeHandler);
    app.use(LoggerMiddleware);
    app.listen(70000);
}
"@
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        $beforeHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $inputPath).Hash
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        $afterHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $inputPath).Hash
        Assert-Equal $afterHash $beforeHash 'input source remains unchanged'
        Assert-True ($result.Routes -eq 3 -and $result.Handlers -eq 2 -and $result.Middleware -eq 1) 'generation counts correct'

        $root = [System.IO.File]::ReadAllText($result.OutputPath)
        $module = [System.IO.File]::ReadAllText($result.ModulePath)
        Assert-Match $root 'let app = feather::create<__feather_generated::Handlers, __feather_generated::Middlewares>\(\);' 'create transformed with generated generics'
        Assert-Match $root 'app\.get\("/", __feather_generated::Handlers\.Handler0\);' 'route handler transformed'
        Assert-Match $root 'app\.get\("/repeat", __feather_generated::Handlers\.Handler0\);' 'reused handler shares variant in transformed root'
        Assert-Match $root 'app\.use\(__feather_generated::Middlewares\.Middleware0\);' 'middleware transformed'
        Assert-Match $root 'app\.listen\(70000, __feather_generated::dispatch, __feather_generated::middleware\);' 'listen call transformed with dispatchers'
        Assert-Match $root 'let message = "app\.listen\(9999\)";' 'unrelated statements and strings preserved'
        Assert-Match $root '// Generated by Feather Generator from app\.goose\. Do not edit\.\nimport app_generated\.dispatchers;\n?$' 'generated marker and import appended'
        Assert-Match $module '// source: app\.goose:29:5' 'source map comment maps first route to original location'
        Assert-Match $module 'HomeHandler\(req, res\);' 'dispatcher calls named handler'
        Assert-Match $module 'feather::commit_response\(res, response\);' 'dispatcher commits response facade'
        Assert-Match $module 'LoggerMiddleware\(phase, request, response\);' 'middleware dispatcher calls named middleware'
        Assert-True ($root.Contains('// app.get("/comment", FakeHandler);')) 'original comments preserved'

        $originalLines = $source -split "`r?`n"
        $generatedLines = $root -split "`r?`n"
        $originalRouteLine = -1
        for ($i = 0; $i -lt $originalLines.Count; $i++) {
            if ($originalLines[$i] -match 'app\.get\("/about", AboutHandler\);') {
                $originalRouteLine = $i
                break
            }
        }
        Assert-True ($originalRouteLine -ge 0) 'original route line located'
        Assert-Match $generatedLines[$originalRouteLine] 'app\.get\("/about", __feather_generated::Handlers\.Handler1\);' 'route remains on its original line'
        $nonEmpty = @($generatedLines | Where-Object { $_.Length -gt 0 })
        Assert-Match $nonEmpty[$nonEmpty.Count - 2] '^// Generated by Feather Generator from app\.goose\. Do not edit\.$' 'marker appended after original content'
        Assert-Equal $nonEmpty[$nonEmpty.Count - 1] 'import app_generated.dispatchers;' 'module import appended last'

        $firstRoot = [System.IO.File]::ReadAllText($result.OutputPath)
        $firstModule = [System.IO.File]::ReadAllText($result.ModulePath)
        $second = Invoke-FeatherGenerate -InputPath $inputPath
        Assert-Equal ([System.IO.File]::ReadAllText($second.OutputPath)) $firstRoot 'deterministic root output'
        Assert-Equal ([System.IO.File]::ReadAllText($second.ModulePath)) $firstModule 'deterministic module output'
    }

    Invoke-Test 'explicit output path and unrelated overwrite protection' {
        $project = New-TestProject 'output_path'
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content (New-BasicProgram -ProjectDirectory $project)
        $unrelated = Write-TestSource -ProjectDirectory $project -FileName 'unrelated.goose' -Content '// user file'
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath -OutputPath $unrelated } 'refusing to overwrite unrelated file' 'unrelated output file refused'
        Assert-Equal ([System.IO.File]::ReadAllText($unrelated)) '// user file' 'unrelated file unchanged'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $project 'unrelated_generated'))) 'no module directory created on refusal'

        $custom = Join-Path $project 'custom.goose'
        $result = Invoke-FeatherGenerate -InputPath $inputPath -OutputPath $custom
        Assert-True (Test-Path -LiteralPath $custom) 'explicit output root created'
        Assert-True (Test-Path -LiteralPath (Join-Path $project 'custom_generated\dispatchers.goose')) 'explicit module generated'
        $root = [System.IO.File]::ReadAllText($custom)
        Assert-Match $root 'import custom_generated\.dispatchers;' 'explicit output imports its own generated module'

        $outDir = Join-Path $project 'generated-output'
        $dirResult = Invoke-FeatherGenerate -InputPath $inputPath -OutputPath $outDir
        Assert-Equal ([System.IO.Path]::GetFileName($dirResult.OutputPath)) 'app.generated.goose' 'directory output uses default generated filename'
        $dirRoot = [System.IO.File]::ReadAllText($dirResult.OutputPath)
        $expectedImport = [System.IO.Path]::GetRelativePath($outDir, (Join-Path $repoRoot 'src')).Replace('\', '/')
        Assert-Match $dirRoot ([regex]::Escape("import feather from `"$expectedImport`";")) 'cross-directory package import path rewritten'
    }

    Invoke-Test 'sidecar settings are preserved in generated companion sidecar' {
        $project = New-TestProject 'sidecar'
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content (New-BasicProgram -ProjectDirectory $project)
        $sidecar = Write-TestSource -ProjectDirectory $project -FileName 'app.build' -Content "c_sources = [`"helper.c`"];`noutput = `"custom_output`";`nc_libs_windows = [`"ws2_32`"];`n"
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        Assert-True ($null -ne $result.SidecarPath) 'result reports sidecar path'
        Assert-True (Test-Path -LiteralPath $result.SidecarPath) 'generated sidecar created'
        $generatedSidecar = [System.IO.File]::ReadAllText($result.SidecarPath)
        Assert-Match $generatedSidecar '^// Generated by Feather Generator from app\.build\. Do not edit\.' 'sidecar marker present'
        Assert-True ($generatedSidecar.Contains('c_sources = ["helper.c"];')) 'sidecar c_sources preserved'
        Assert-True ($generatedSidecar.Contains('output = "custom_output";')) 'sidecar output setting preserved'
        Assert-True ($generatedSidecar.Contains('c_libs_windows = ["ws2_32"];')) 'sidecar linker setting preserved'

        $outDir = Join-Path $project 'elsewhere'
        Assert-Throws { Invoke-FeatherGenerate -InputPath $inputPath -OutputPath $outDir } 'cross-directory output is not supported when the input has a \.build sidecar' 'cross-directory sidecar output clearly rejected'
        Assert-Equal ([System.IO.File]::ReadAllText($sidecar)) "c_sources = [`"helper.c`"];`noutput = `"custom_output`";`nc_libs_windows = [`"ws2_32`"];`n" 'original sidecar unchanged'
    }

    Invoke-Test 'scanner handles nested comments, escaped literals, character quotes, and unusual whitespace' {
        $project = New-TestProject 'scanner_edge_cases'
        $source = @"
import feather from "$(Get-ImportPath -ProjectDirectory $project)";
fn HomeHandler(req: feather::Request&, res: feather::Response&) {}
fn main() {
    /* outer /* inner app.get("/nested_comment", Fake); */ still comment */
    let escaped = "quote \" and slash \\ and fake app.get(\"/escaped\", Fake);";
    let raw = """multi
line app.post("/raw", Fake);""";
    let dq = '"';
    let sq = 'a';
    let hashed = "# not a comment";
    let `tapp`t = `f`tfeather`t::`tcreate`t(`t)`t;
    app.get("/real\"path", HomeHandler); // trailing comment with app.put("/fake", Fake);
    app.listen(70000);
}
"@.Replace('`t', "`t").Replace('`f', "`f")
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content $source
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        Assert-Equal $result.Routes 1 'only real route found among scanner edge cases'
        Assert-Equal $result.Discovery.Routes[0].PathToken.Text '"/real\"path"' 'escaped route path token preserved'
        $generated = [System.IO.File]::ReadAllText($result.OutputPath)
        Assert-Match $generated 'app\.get\("/real\\"path", __feather_generated::Handlers\.Handler0\); // trailing comment with app\.put\("/fake", Fake\);' 'transformed route preserves path and trailing comment'
        Assert-True ($generated.Contains('let escaped = "quote \" and slash \\ and fake app.get(\"/escaped\", Fake);";')) 'escaped string literal unchanged'
        Assert-True ($generated.Contains('let raw = """multi')) 'multi-line raw string unchanged'
    }

    Invoke-Test 'malformed and incomplete sources report located diagnostics without artifacts' {
        $cases = @(
            @{ Name = 'empty'; Content = ''; Pattern = 'empty\.goose:1:1: main function not found'; Reason = 'empty file diagnostic' },
            @{ Name = 'no_main'; Content = "fn helper() {}`n"; Pattern = 'no_main\.goose:1:1: main function not found'; Reason = 'missing main diagnostic' },
            @{ Name = 'unclosed_brace'; Content = 'fn main() {'; Pattern = "unclosed_brace\.goose:1:11: unclosed '\{'"; Reason = 'unclosed brace diagnostic' },
            @{ Name = 'unclosed_paren'; Content = 'fn main() { app.get("/", H; }'; Pattern = "unclosed_paren\.goose:1:20: unclosed '\('"; Reason = 'unclosed paren diagnostic' },
            @{ Name = 'unclosed_bracket'; Content = 'fn main() { let x = [1, 2; }'; Pattern = "unclosed_bracket\.goose:1:21: unclosed '\['"; Reason = 'unclosed bracket diagnostic' },
            @{ Name = 'unmatched_brace'; Content = 'fn main() { } }'; Pattern = "unmatched_brace\.goose:1:15: unmatched '\}'"; Reason = 'unmatched brace diagnostic' },
            @{ Name = 'unterminated_string'; Content = 'fn main() { let s = "unterminated; }'; Pattern = 'unterminated_string\.goose:1:21: unterminated string literal'; Reason = 'unterminated string diagnostic' },
            @{ Name = 'unterminated_raw'; Content = 'fn main() { let s = """unterminated'; Pattern = 'unterminated_raw\.goose:1:21: unterminated raw string literal'; Reason = 'unterminated raw string diagnostic' },
            @{ Name = 'unterminated_comment'; Content = "fn main() {`n/* unterminated"; Pattern = 'unterminated_comment\.goose:2:1: unterminated block comment'; Reason = 'unterminated comment diagnostic' },
            @{ Name = 'bare_cr'; Content = "fn main() {`r}"; Pattern = 'bare_cr\.goose:1:12: carriage return without line feed is not allowed'; Reason = 'bare CR diagnostic' },
            @{ Name = 'no_binding'; Content = "import feather from `"$(Get-ImportPath -ProjectDirectory $tempRoot)`";`nfn main() { }"; Pattern = 'no_binding\.goose:2:1: no application binding found'; Reason = 'no binding diagnostic' },
            @{ Name = 'no_routes'; Content = "import feather from `"$(Get-ImportPath -ProjectDirectory $tempRoot)`";`nfn main() { let app = feather::create(); app.listen(70000); }"; Pattern = 'no_routes\.goose:2:1: no route registrations found'; Reason = 'no routes diagnostic' }
        )
        $malformedProject = New-TestProject 'malformed_sources'
        foreach ($case in $cases) {
            $path = Write-TestSource -ProjectDirectory $malformedProject -FileName ($case.Name + '.goose') -Content $case.Content
            Assert-Throws { Invoke-FeatherGenerate -InputPath $path } $case.Pattern $case.Reason
        }
        $invalidUtf8 = Join-Path $malformedProject 'bad_utf8.goose'
        [System.IO.File]::WriteAllBytes($invalidUtf8, [byte[]](0xFF, 0xFE, 0x00, 0x41))
        Assert-Throws { Invoke-FeatherGenerate -InputPath $invalidUtf8 } 'file is not valid UTF-8' 'invalid UTF-8 diagnostic'
        $generatedEntries = @(Get-ChildItem -LiteralPath $malformedProject -Force | Where-Object {
            $_.Name.EndsWith('.generated.goose') -or $_.Name.EndsWith('_generated') -or $_.Name.EndsWith('.generated.build')
        })
        Assert-Equal $generatedEntries.Count 0 'malformed source cases leave no generated artifacts'
    }

    Invoke-Test 'transformation preserves BOM, CRLF, line count, and unrelated content' {
        $project = New-TestProject 'preservation'
        $import = Get-ImportPath -ProjectDirectory $project
        $lines = @(
            "import feather from `"$import`";",
            "import std;",
            "",
            "// unrelated comment app.get(`"/comment`", Fake);",
            "fn HomeHandler(req: feather::Request&, res: feather::Response&) {}",
            "fn main() {",
            "	let note = `"app.listen(9999) and app.get(\`"/fake\`", Fake);`";",
            "	let app = feather::create(); // create note",
            "	app.get(`"/route`", HomeHandler); // route note",
            "	app.listen(70000); // listen note",
            "}"
        )
        $source = ($lines -join "`r`n") + "`r`n"
        $inputPath = Join-Path $project 'app.goose'
        $utf8Bom = [System.Text.UTF8Encoding]::new($true)
        [System.IO.File]::WriteAllBytes($inputPath, $utf8Bom.GetPreamble() + [System.Text.UTF8Encoding]::new($false).GetBytes($source))
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        $generatedBytes = [System.IO.File]::ReadAllBytes($result.OutputPath)
        Assert-True ($generatedBytes.Length -ge 3 -and $generatedBytes[0] -eq 0xEF -and $generatedBytes[1] -eq 0xBB -and $generatedBytes[2] -eq 0xBF) 'UTF-8 BOM preserved in generated root'
        $generatedText = [System.Text.UTF8Encoding]::new($false).GetString($generatedBytes, 3, $generatedBytes.Length - 3)
        Assert-Match $generatedText '\Aimport feather from "' 'generated root starts with original import'
        Assert-True (-not [regex]::IsMatch($generatedText, '(?<!\r)\n')) 'generated root uses CRLF line endings only'
        $generatedLines = $generatedText -split "`r`n"
        Assert-True ($generatedLines.Count -ge $lines.Count) 'generated root contains all original lines'
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($i -eq 7) {
                Assert-Match $generatedLines[$i] 'let app = feather::create<__feather_generated::Handlers, __feather_generated::Middlewares>\(\); // create note' 'create line transformed with comment preserved'
            } elseif ($i -eq 8) {
                Assert-Match $generatedLines[$i] 'app\.get\("/route", __feather_generated::Handlers\.Handler0\); // route note' 'route line transformed with comment preserved'
            } elseif ($i -eq 9) {
                Assert-Match $generatedLines[$i] 'app\.listen\(70000, __feather_generated::dispatch, __feather_generated::middleware\); // listen note' 'listen line transformed with comment preserved'
            } else {
                Assert-Equal $generatedLines[$i] $lines[$i] "unrelated line $i unchanged byte-for-byte"
            }
        }
        Assert-Match $generatedLines[$lines.Count] '^// Generated by Feather Generator from app\.goose\. Do not edit\.$' 'marker line appended after original content'
        Assert-Equal $generatedLines[$lines.Count + 1] 'import app_generated.dispatchers;' 'module import appended last'
    }

    Invoke-Test 'sidecar CRLF and BOM are preserved' {
        $project = New-TestProject 'sidecar_preserve'
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'app.goose' -Content (New-BasicProgram -ProjectDirectory $project)
        $sidecarPath = Join-Path $project 'app.build'
        $sidecarText = "c_sources = [`"helper.c`"];`r`noutput = `"out`";`r`n"
        [System.IO.File]::WriteAllBytes($sidecarPath, [System.Text.UTF8Encoding]::new($true).GetPreamble() + [System.Text.UTF8Encoding]::new($false).GetBytes($sidecarText))
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        $generatedSidecarBytes = [System.IO.File]::ReadAllBytes($result.SidecarPath)
        Assert-True ($generatedSidecarBytes.Length -ge 3 -and $generatedSidecarBytes[0] -eq 0xEF -and $generatedSidecarBytes[1] -eq 0xBB -and $generatedSidecarBytes[2] -eq 0xBF) 'sidecar BOM preserved'
        $generatedSidecarText = [System.Text.UTF8Encoding]::new($false).GetString($generatedSidecarBytes, 3, $generatedSidecarBytes.Length - 3)
        Assert-True (-not [regex]::IsMatch($generatedSidecarText, '(?<!\r)\n')) 'sidecar CRLF preserved'
        Assert-True ($generatedSidecarText.Contains("c_sources = [`"helper.c`"];")) 'sidecar content preserved'
    }

    Invoke-Test '100-route benchmark generates deterministically' {
        $project = New-TestProject 'benchmark'
        $lines = [System.Collections.Generic.List[string]]::new()
        $lines.Add("import feather from `"$(Get-ImportPath -ProjectDirectory $project)`";")
        for ($i = 0; $i -lt 10; $i++) {
            $lines.Add("fn Handler$i(req: feather::Request&, res: feather::Response&) {}")
        }
        $lines.Add('fn main() {')
        $lines.Add('    let app = feather::create();')
        for ($i = 0; $i -lt 100; $i++) {
            $lines.Add("    app.get(`"/route/$i`", Handler$($i % 10));")
        }
        $lines.Add('    app.listen(70000);')
        $lines.Add('}')
        $inputPath = Write-TestSource -ProjectDirectory $project -FileName 'bench.goose' -Content ($lines -join "`n")
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Invoke-FeatherGenerate -InputPath $inputPath
        $watch.Stop()
        Assert-Equal $result.Routes 100 'benchmark generated 100 routes'
        Assert-Equal $result.Handlers 10 'benchmark generated 10 unique handlers'
        Write-Output ([string]::Format([System.Globalization.CultureInfo]::InvariantCulture, 'BENCHMARK 100 routes, 10 handlers: {0:N2} ms', $watch.Elapsed.TotalMilliseconds))
    }

    Write-Output "All generator unit tests passed ($script:Passed tests)."
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
