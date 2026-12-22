# Feather Generator

External build-time source generator for Feather applications. It lets developers register named handlers with `feather::create()`, `app.get(...)`, and `app.listen(...)`/`app.listen_config(config, error)` without hand-writing handler/middleware enums or dispatcher functions. Literal route paths are validated against router rules, and duplicate route shapes, unsupported route methods, and wrong-arity startup calls are rejected with source-located diagnostics.

Requirements: Windows PowerShell 7 (`pwsh`), Goose v2026.6 (the only verified compiler version), and CLANG64 for native builds. No external dependencies are required. The generator does not check Goose itself; the Feather CLI enforces Goose v2026.6 for `check`/`build`/`run`. Bare `import feather;` is unsupported with Goose v2026.6; declare the package source explicitly (`import feather from "<path to src>";`).

## Quick start

From the repository root:

```powershell
.\tools\feather-generator\feather.cmd generate tools\feather-generator\examples\basic_app.goose
goose check tools\feather-generator\examples\basic_app.generated.goose
goose build tools\feather-generator\examples\basic_app.generated.goose --cc E:\Tools\msys2\clang64\bin\clang.exe
```

Add `tools\feather-generator` to `PATH` to invoke the command as `feather generate app.goose`.

Generation and building are separate steps in the generator itself. Direct `goose build app.goose` does not run the generator. For unified `feather check` / `feather build` / `feather run`, use the Feather CLI in `tools/feather-cli/`; see `docs/cli.md`. The older `tools\feather-generator\feather.cmd` shim remains available for `feather generate`.

## Supported subset

```goose
import feather from "../../src";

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

fn main() {
    let app = feather::create();

    app.get("/", HomeHandler);
    app.get("/about", AboutHandler);

    app.listen(3000);
}
```

Configured startup uses two arguments; generated dispatchers are appended automatically:

```goose
var config = default_server_config();
var error: i64 = 0;
app.listen_config(config, error);
```

Optional named middleware:

```goose
app.use(LoggerMiddleware);
```

The middleware function has the raw signature `(phase: MiddlewarePhase, request: HttpRequest&, response: HttpResponse&) -> MiddlewareAction`. No dummy middleware enum is required when `app.use` is absent.

## Command options

```text
feather generate <input.goose> [--out <output.goose|directory>] [--force]
feather generate --help
```

Default output for `app.goose`:

```text
app.generated.goose
app_generated/dispatchers.goose
app.generated.build          (only when app.build exists)
```

The original source is never modified. Existing generated artifacts can be regenerated; unrelated output files require explicit `--force`.

## Files

- `feather.cmd`, `feather.ps1`: Windows PowerShell wrapper for `feather generate`.
- `src/Scanner.ps1`: position-tracking Goose lexer for the restricted subset.
- `src/Discovery.ps1`: app/route/middleware discovery, declaration resolution, diagnostics.
- `src/Generator.ps1`: deterministic file generation, marker ownership checks, staging/rollback.
- `tests/run-unit-tests.ps1`: scanner, discovery, route validation/duplicate diagnostics, `listen_config` transformation, generation, sidecar, and benchmark tests.
- `tests/run-integration-tests.ps1`: real CLI plus Goose `check`/`run`/`build`, generated `listen_config`, curl, sidecar, and cleanup tests.
- `examples/`: generated-source examples, including a `.build` sidecar example.

## Tests

```powershell
pwsh -NoProfile -File .\tools\feather-generator\tests\run-unit-tests.ps1
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
pwsh -NoProfile -File .\tools\feather-generator\tests\run-integration-tests.ps1 -Cc $cc
```

The integration script uses port `18085` for its generated server and removes its temporary project and executables in `finally` blocks.

See `docs/generator.md` for full syntax rules, output layout, `.build` handling, source mapping, diagnostics, and limitations.
