# Feather CLI

Unified command-line workflow for Feather applications:

```powershell
feather generate app.goose
feather check app.goose
feather build app.goose
feather run app.goose
```

The CLI reuses the existing generator from `tools/feather-generator/`; it does not reimplement scanning, discovery, enum generation, dispatcher generation, or source transformation. Direct `goose build app.goose` does not run the generator.

Current version: `0.17.0`. Requirements: Windows, PowerShell 7 (`pwsh`), Goose v2026.6 (verified and enforced by `check`/`build`/`run`), and CLANG64 for native builds. Other Goose versions are rejected with actionable errors until tested.

## Development invocation

From the repository root:

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'

.\tools\feather-cli\feather.cmd --help
.\tools\feather-cli\feather.cmd --version
.\tools\feather-cli\feather.cmd check app.goose --cc $cc
.\tools\feather-cli\feather.cmd build app.goose --cc $cc
.\tools\feather-cli\feather.cmd run app.goose --cc $cc -- --port 8080
.\tools\feather-cli\feather.cmd generate app.goose
```

Or add `tools\feather-cli` to the current session `PATH`:

```powershell
$env:Path = (Resolve-Path .\tools\feather-cli).Path + ';' + $env:Path
feather check app.goose --cc $cc
```

The old generator shim `tools\feather-generator\feather.cmd` remains available for `feather generate`.

## Installation

```powershell
pwsh -NoProfile -File .\tools\feather-cli\install.ps1
```

Default destination: `%LOCALAPPDATA%\Feather`. The installer copies the CLI and generator `src` modules and writes `<destination>\bin\feather.cmd`. Options:

```powershell
pwsh -NoProfile -File .\tools\feather-cli\install.ps1 -Destination "D:\Tools\Feather"
pwsh -NoProfile -File .\tools\feather-cli\install.ps1 -AddToUserPath
```

Add `<destination>\bin` to `PATH` (or rerun with `-AddToUserPath` and open a new terminal). The installer rejects destinations inside the repository `tools` directory and copies only the CLI/generator `src` modules and entry scripts. The repository does not claim the CLI is globally installed unless you run the installer and configure `PATH`.

## Command options

```text
feather --help
feather --version
feather generate <input.goose> [--out <output.goose|directory>] [--force]
feather check <input.goose> [--goose <path>] [--cc <compiler>] [goose options] [-- <extra goose args...>]
feather build <input.goose> [--out <exe>|-o <exe>] [--goose <path>] [--cc <compiler>] [goose options] [-- <extra goose args...>]
feather run <input.goose> [--goose <path>] [--cc <compiler>] [goose options] [-- <application args...>]
```

- Goose compiler lookup: `--goose <path>`, then `FEATHER_GOOSE`, then `goose` on `PATH`. `check`/`build`/`run` run `goose version` and require v2026.6.
- C compiler: pass `--cc <path>` or set `GOOSE_CC` (resolved by Goose).
- `run` forwards everything after `--` to the application; it never sends those arguments to the generator or Goose.
- `build` preserves `.build` sidecar settings including `output`, `c_sources`, `c_flags_cc`, and `c_libs_windows`. A sidecar or local module import forces same-directory unique staging so relative paths stay valid.
- Default existing executables are protected; pass `--out` to overwrite explicitly.
- Temporary workspaces use unique GUID names and owner metadata (PID + process start ticks). Cleanup removes generated artifacts before owner metadata; dead owned workspaces/run temp directories are recovered on the next invocation, while active workspaces and unrelated files are preserved.
- Generator errors, Goose compiler errors, version check failures, launch errors, and application exit codes are kept distinct. See `docs/cli.md` for exit-code details and `docs/production-readiness.md` for the audit.
- `feather.cmd` inherits `cmd.exe` batch `%*` limits for `&`, `^`, embedded quotes, and empty arguments. Use explicit quoting for `cmd.exe` or the direct PowerShell entry point (`pwsh -NoProfile -File <tools>\feather-cli\feather.ps1 ...`) which preserves argument boundaries.
- Bare `import feather;` is unsupported with Goose v2026.6; declare the package source explicitly (`import feather from "<path to src>";`).

## Files

- `feather.cmd`, `feather.ps1`: Windows launcher and entry point.
- `install.ps1`: reproducible local installation.
- `src/Arguments.ps1`: parser and help text.
- `src/Compiler.ps1`: Goose discovery and process execution.
- `src/Workspace.ps1`: staging, output resolution, cleanup.
- `src/Commands.ps1`: command orchestration.
- `src/FeatherCli.psm1`: module entry that loads the existing generator module.
- `tests/run-unit-tests.ps1`, `tests/run-integration-tests.ps1`.

## Tests

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
pwsh -NoProfile -File .\tools\feather-cli\tests\run-unit-tests.ps1
pwsh -NoProfile -File .\tools\feather-cli\tests\run-integration-tests.ps1 -Cc $cc
```

The integration script uses ports `18086` (run termination) and `18087` (stale recovery) and removes temporary projects and executables, including installation outside the repository.

See `docs/cli.md` for architecture, `.build` behavior, workspace recovery, error handling, limitations, and verification scope. See `docs/production-readiness.md` for the Milestone 16 audit.
