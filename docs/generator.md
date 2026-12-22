# Feather Source Generator

Milestone 14 adds an external build-time source generator for a deliberately restricted Goose source subset. It removes manual handler/middleware enums, dispatcher functions, explicit `feather::create<H, M>()` generics, and dispatcher arguments from `app.listen(...)`. Milestone 16 adds reliability regression coverage and documents the verified Goose compatibility boundary; Milestone 17 adds `app.listen_config(...)` transformation, generation-time route validation/duplicate diagnostics, and unsupported route-method diagnostics. Generator semantics otherwise remain unchanged.

Verified environment:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
PowerShell 7.6.6
Windows 11, Winsock2 loopback
```

## Generation is not building

`feather generate` only scans the developer source and writes generated Goose files. It does not invoke `goose`, compile C, or run a server program.

Direct `goose build app.goose` does **not** invoke the generator. Compile the generated root explicitly:

```powershell
feather generate app.goose
goose check app.generated.goose
goose build app.generated.goose --cc $cc
```

The two-step workflow remains supported. Milestone 15 adds `feather check`, `feather build`, and `feather run` through the separate Feather CLI (`tools/feather-cli/`, documented in `docs/cli.md`), which reuses this generator and invokes Goose as an external process. The CLI checks Goose v2026.6 via `goose version`; the generator itself does not invoke Goose. Direct `goose build app.goose` still does not invoke generation, and Goose has no pre-build generator hook; `app.build` cannot express source generation.

Generated code and generator output are verified only with Goose v2026.6. No compatibility range with older/newer Goose versions is claimed; only v2026.6 is installed and tested in this environment. Correct import workflow: declare the package source explicitly in the root file (`import feather from "<path to Feather src>";`); bare `import feather;` fails with Goose v2026.6 (`cannot find the module feather`).

## Implementation language and layout

The generator is implemented in PowerShell 7 with no external dependencies or build step. PowerShell is available on the Windows target, the repository already uses PowerShell integration scripts, and a script tool avoids adding a second native toolchain outside the documented Goose/CLANG64 runtime setup.

```text
tools/feather-generator/
  feather.cmd                  Windows command shim
  feather.ps1                  CLI entry point
  src/
    FeatherGenerator.psm1      module entry
    Scanner.ps1                position-tracking Goose lexer
    Discovery.ps1              app/route/middleware discovery and declaration checks
    Generator.ps1              deterministic generation, ownership checks, atomic writes
  tests/
    run-unit-tests.ps1
    run-integration-tests.ps1
  examples/
    basic_app.goose
    middleware_app.goose
    sidecar_app.goose
    sidecar_app.build
    sidecar_helper.c
```

## Command

Add `tools\feather-generator` to `PATH`, or invoke the shim by path:

```powershell
feather generate app.goose
.\tools\feather-generator\feather.cmd generate app.goose
```

Supported options:

```text
feather generate <input.goose> [--out <output.goose|directory>] [--force]
feather generate --help
```

Summary output:

```text
Feather Generator
-----------------
Input: app.goose
Routes discovered: 2
Handlers generated: 2
Middleware generated: 0
Generated source: app.generated.goose
Generated module: app_generated/dispatchers.goose
Generation completed successfully.
```

Behavior:

- Accepts exactly one `.goose` input file and validates that it exists.
- Defaults output beside the input as `<stem>.generated.goose`.
- `--out file.goose` selects a generated root filename; `--out directory` uses the default generated filename in that directory.
- Cross-directory output is supported when relative package imports can be rewritten and the input has no `.build` sidecar or local root-module imports.
- Never writes the input source. An output path equal to the input is rejected.
- Existing generated files are overwritten by a later generation. An existing file without the Feather Generator marker is rejected unless `--force` is passed explicitly.
- Generator errors return a nonzero exit code and print diagnostics to stderr.
- Output is deterministic for identical source and options.

## Supported application syntax

Handlers use the Milestone 13 facade:

```goose
fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Hello, World!");
}
```

The developer writes one application binding directly inside `main`:

```goose
let app = feather::create();
```

`var app = feather::create();` is also accepted. The binding must be untyped and use no explicit generic arguments. The generator replaces it with:

```goose
let app = feather::create<__feather_generated::Handlers, __feather_generated::Middlewares>();
```

Direct statements in `main` register routes in source order:

```goose
app.get("/", HomeHandler);
app.head("/health", HealthHandler);
app.post("/users", CreateUserHandler);
app.put("/users", UpdateUserHandler);
app.patch("/users", PatchUserHandler);
app.delete("/users", DeleteUserHandler);
app.options("/users", OptionsHandler);
```

- Path must be one string literal, start with `/`, contain only printable ASCII bytes (33..126), and not contain `?`.
- Static and `:param` segments are validated at generation time with the same rules as the Feather router: parameter names are 1-32 ASCII letters, digits, or `_`, unique per pattern, at most 8 per route; empty segments are rejected except root `/` and one trailing slash. Invalid paths produce a located diagnostic before any output is written.
- Handler must be a named function identifier, optionally namespace-qualified (`handlers::HomeHandler`).
- Multiple routes may reference the same handler; the handler gets one generated enum variant.
- Duplicate route registrations are rejected at generation time when the method and equivalent pattern shape match (parameter names do not distinguish shapes; different methods on the same shape are allowed). The diagnostic names the original location and previous registration.
- `app.connect` and `app.trace` are rejected with an unsupported-route-method diagnostic. Supported generated route methods are the seven listed above.
- Route registrations must be direct statements in `main` and must end with `;`.

Optional named middleware registration:

```goose
app.use(LoggerMiddleware);
```

Named middleware has the existing raw middleware shape without a dispatcher tag:

```goose
fn LoggerMiddleware(
    phase: MiddlewarePhase,
    request: HttpRequest&,
    response: HttpResponse&
) -> MiddlewareAction {
    return MiddlewareAction.Continue;
}
```

Applications without middleware need no user-defined middleware enum or dummy function. The generated module uses an internal `Middlewares { None }` placeholder and a no-op dispatcher.

Direct `app.listen` or `app.listen_config` calls with the developer-supplied arguments:

```goose
app.listen(3000);
app.listen_config(config, error);
```

The generator appends the generated dispatcher function values:

```goose
app.listen(3000, __feather_generated::dispatch, __feather_generated::middleware);
app.listen_config(config, error, __feather_generated::dispatch, __feather_generated::middleware);
```

Zero or multiple direct `app.listen`/`app.listen_config` calls are supported; each direct call is transformed. `app.listen(port)` requires exactly one argument. `app.listen_config` requires exactly two arguments (`config`, `error`); the runtime receives the same configuration and error arguments plus the generated dispatchers. Wrapped or nested calls are rejected.

The repository examples import Feather with an explicit package source:

```goose
import feather from "../../../src";
```

The generator preserves valid root imports. A package-manager `import feather;` is preserved unchanged if the surrounding Goose setup can resolve it; this repository's tests use the explicit relative package import.

## Unsupported syntax

The generator rejects unsupported forms instead of attempting a general Goose parse or silent partial transformation:

- Dynamic or non-literal route paths (`app.get(path, Handler);`).
- Handler expressions, handler calls, variables, array indexes, or conditional handlers (`HomeHandler()`, `handlers[i]`, `cond ? A : B`).
- Multi-line handler name expressions.
- Multiple application instances, application aliases (`let other = app;`), typed router bindings, or explicit generic arguments on `feather::create<...>()`.
- Route or middleware registrations outside `main`, inside nested blocks, conditionals, loops, helper functions, or wrapped in expressions such as `assert(app.get(...))`.
- `app.use(...)` with expressions or multiple arguments.
- Invalid route path literals (missing leading `/`, query marker `?`, empty segment, invalid/duplicate/too many parameters, non-ASCII or control bytes) are rejected with source locations.
- Duplicate route registrations of the same method and equivalent pattern shape are rejected with the previous registration location.
- Unsupported route methods (`app.connect`, `app.trace`) and wrong-arity `app.listen_config(...)` calls are rejected.
- Zero/multiple-argument `app.listen(...)` calls or wrapped `app.listen`/`app.listen_config` calls.
- Nested/local handler declarations that are not visible to the generated module.
- Ambiguous overloaded handler names or missing handler/local-declaration matches when imports are resolvable.
- Generic explicit handler arguments and dynamic runtime function values (Goose does not support runtime function values anyway).
- Multiple root source files or automatic compiler invocation.
- Any concurrency, keep-alive, TLS, HTTP/2, transport, or runtime protocol change.

## Output layout

For `app.goose`:

```text
app.goose                      developer source, never modified
app.generated.goose            transformed root
app_generated/
  dispatchers.goose            generated enums, dispatchers, and source map comments
app.generated.build            copied sidecar, only when app.build exists
```

The generated root appends only two lines after the original source (preserving original line numbers):

```goose
// Generated by Feather Generator from app.goose. Do not edit.
import app_generated.dispatchers;
```

Generated files are build artifacts. Remove `*.generated.goose`, `<stem>_generated/` directories, and `*.generated.build` when cleaning generated output. The generator never deletes the input source or unrelated user files.

## Generated module

The generated module uses namespace `__feather_generated` and the verified Feather dispatcher contract:

```goose
// Generated by Feather Generator from app.goose. Do not edit.
namespace __feather_generated;

enum Handlers {
    Handler0,
    Handler1
}

enum Middlewares {
    None
}

fn dispatch(
    handler: Handlers,
    request: HttpRequest&,
    params: const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    var req = feather::new_request(request, params);
    var res = feather::wrap_response(response);

    if handler == Handlers.Handler0 {
        // source: app.goose:12:5
        HomeHandler(req, res);
    } else if handler == Handlers.Handler1 {
        // source: app.goose:18:5
        AboutHandler(req, res);
    } else {
        return HandlerResult.Error;
    }

    feather::commit_response(res, response);
    return HandlerResult.Ok;
}

fn middleware(
    tag: Middlewares,
    phase: MiddlewarePhase,
    request: HttpRequest&,
    response: HttpResponse&
) -> MiddlewareAction {
    return MiddlewareAction.Continue;
}
```

With `app.use(NamedMiddleware)`, the enum contains `Middleware0`, `Middleware1`, … in first-seen order. Each branch calls `NamedMiddleware(phase, request, response)` and returns its `MiddlewareAction`. The dispatcher uses existing Feather request/response facades and response commit behavior; no runtime HTTP/routing/middleware code was duplicated.

## Root transformation

The transformed root:

1. Inserts `<__feather_generated::Handlers, __feather_generated::Middlewares>` after `create` in the single untyped binding.
2. Replaces each route handler argument with `__feather_generated::Handlers.HandlerN`.
3. Replaces each middleware argument with `__feather_generated::Middlewares.MiddlewareN`.
4. Inserts `, __feather_generated::dispatch, __feather_generated::middleware` before the closing `)` of each direct `app.listen(...)` or `app.listen_config(...)`.
5. Rewrites relative package import paths when `--out` selects another directory.
6. Appends the generated marker and module import at the end.

All unrelated statements, comments, strings, handler bodies, and source order are preserved. Original source lines keep their line numbers; appended marker/import lines come after them. Columns can shift on modified lines because handler names are replaced with generated tags.

## Source scanner and discovery

`Scanner.ps1` is a restricted Goose lexer, not a general parser and not a regex/substring route search. It tracks character offsets, 1-based line and column, and distinguishes identifiers, keywords, string/raw-string/character literals, numeric literals, punctuation, comments, and whitespace. It handles escaped quotes, nested block comments, raw strings, nested braces/parentheses, and reports unterminated strings/comments with original locations. Whitespace and comments produce no tokens; route discovery never sees text inside them.

`Discovery.ps1` matches balanced delimiters across tokens, finds the unique top-level `fn main`, locates direct application calls, parses arguments by top-level commas, and checks handler/middleware identifiers. It scans root top-level declarations and resolves local module/package imports to find handler declarations. Duplicate declarations used as a handler or middleware are rejected as ambiguous. Missing declarations are rejected when all imports are locally resolvable; unresolved external package imports defer missing-symbol checking to the Goose compiler.

## Handler and middleware registry

Each unique named handler gets one deterministic variant in first-seen order:

```text
HomeHandler     -> Handler0
AboutHandler    -> Handler1
handlers::Home  -> Handler2
```

Each route stores its original line/column, canonical handler reference, generated variant, and resolved declaration location. The registry preserves route order; duplicate equivalent route shapes are rejected during discovery. Middleware uses the same design with `Middleware0`, `Middleware1`, … and a `None` placeholder only when no middleware is registered.

Generated variant names use only `HandlerN`/`MiddlewareN` identifiers, so arbitrary namespace names, punctuation, or duplicate short names cannot produce invalid enum identifiers. The generated namespace and enum types remain technically visible because Goose has no privacy controls.

## `.build` sidecar handling

If `app.goose` has `app.build`, generation writes `app.generated.build` with the original sidecar settings prefixed by a generated-file marker. Because the generated root stays in the same directory by default, relative `c_sources`, `c_headers`, `c_include`, `c_flags_*`, linker settings, and `output` settings remain valid. The original sidecar is never changed.

Cross-directory `--out` with a `.build` sidecar is rejected clearly because sidecar paths are resolved relative to the root directory and cannot be safely rewritten without parsing and validating every sidecar key. Sidecars are not used as a compiler generation hook; `pre_build` and similar keys are not supported by Goose.

## Build and run workflow

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
feather generate tools\feather-generator\examples\basic_app.goose
goose check tools\feather-generator\examples\basic_app.generated.goose
goose build tools\feather-generator\examples\basic_app.generated.goose --cc $cc
```

For the sidecar example:

```powershell
feather generate tools\feather-generator\examples\sidecar_app.goose
goose check tools\feather-generator\examples\sidecar_app.generated.goose
goose build tools\feather-generator\examples\sidecar_app.generated.goose --cc $cc
```

The sidecar example preserves `output = "sidecar_app_built";`, builds `sidecar_app_built.exe`, and prints the C helper value plus the generated route count.

## Diagnostics and source mapping

Generator diagnostics use the original source path and location:

```text
app.goose:6:13: dynamic route paths are not supported yet
  Reason: route path must be one string literal.
```

Generator errors come from `feather generate` and exit nonzero. Goose compiler errors have Goose's own format; `feather generate` does not invoke Goose or use `--diagnostics json`.

Source mapping implemented in this milestone:

- The transformed root preserves all original line numbers; generated marker/import lines are appended after original content.
- Each generated dispatcher branch has a `// source: <input-relative-to-output>:<line>:<column>` comment naming the original route or middleware registration.
- Handler bodies and unrelated original code remain in the original files, so their Goose diagnostics already point at original files.

Not implemented: automatic compilation or remapping of Goose diagnostics when the user later runs Goose. If Goose reports an error inside `dispatchers.goose`, use the branch source comment to find the original route registration. Column numbers on rewritten root lines can differ from original columns; the Feather CLI reports generated paths/locations honestly and does not rewrite Goose diagnostics. See `docs/production-readiness.md` for concrete shifted-column and dispatcher-line examples.

Examples of Milestone 17 generation-time diagnostics (original line/column, relevant input, and suggested correction):

```text
app.goose:6:13: invalid route path
  Reason: route pattern 'users' must start with '/'.
app.goose:6:13: duplicate route registration
  Reason: GET /users/:name duplicates /users/:id registered at app.goose:5:13; parameter names do not distinguish duplicate routes. Remove the duplicate or use another method or pattern.
app.goose:5:9: unsupported route method 'app.trace'
  Reason: Feather routes support app.get, app.head, app.post, app.put, app.patch, app.delete, and app.options.
app.goose:7:5: unsupported app.listen_config call
  Reason: use app.listen_config(config, error); the generator adds dispatcher arguments automatically.
```

## Limitations

- Restricted source subset only; no general Goose parser or arbitrary route expressions.
- Handlers must be visible top-level functions in the root or locally scanned imports/packages. Runtime function values and nested handlers are not supported by Goose/Feather.
- Typed router bindings, explicit `feather::create<...>()` generics, and route/middleware calls inside helper functions are rejected. `app.listen_config(config, error)` direct calls are supported; wrapped `listen`/`listen_config` calls are rejected.
- No named-handler middleware facade; middleware uses the raw `(phase, request, response)` signature.
- Generated module namespace is fixed to `__feather_generated` per generated program.
- PowerShell 7 is required; the `.cmd` launcher is Windows-first. The generator itself performs only local file system operations.
- The generator itself does not invoke Goose, implement a package manager, compiler plugin, caching, or automatic diagnostic remapper. The separate Feather CLI (`tools/feather-cli/`) provides `feather check`, `feather build`, and `feather run` orchestration, including owner metadata, safe ordered cleanup, and stale-workspace recovery; see `docs/cli.md` and `docs/production-readiness.md`.
- Bare `import feather;` without a package source is not supported by Goose v2026.6; root files must use `import feather from "<path>";`. Local package-directory workflow is tested; remote package publishing is not.
- No concurrency, keep-alive, TLS, HTTP/2, transport, or runtime protocol behavior was added.
- Generation time is linear for ordinary source; the 100-route benchmark measured roughly 280-350 ms across runs on the verified machine. No performance SLA is claimed.

## Tests

```powershell
pwsh -NoProfile -File tools/feather-generator/tests/run-unit-tests.ps1
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
pwsh -NoProfile -File tools/feather-generator/tests/run-integration-tests.ps1 -Cc $cc
```

Unit tests cover scanner (including nested comments, escaped/raw strings, character quotes, unusual whitespace, malformed/unterminated input), discovery, located diagnostics, invalid/duplicate route diagnostics, unsupported route-method and `listen_config` arity checks, `listen_config` dispatcher injection, malformed/incomplete source handling, deterministic generation, BOM/CRLF/line preservation, unrelated-content preservation, output ownership, sidecar BOM/CRLF and sidecar copying, and a 100-route benchmark. Integration tests run the real `feather.cmd` command and Goose `check`, `run`, `build`, generated middleware/facade behavior, generated `listen_config` execution, curl on port `18085`, `.build` sidecar compilation/output, and failure cleanup. Temporary integration directories, generated files, and executables are removed by the scripts.
