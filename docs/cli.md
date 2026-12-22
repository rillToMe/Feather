# Feather CLI

Milestone 15 added the first usable Feather command-line interface; Milestone 16 hardens its workspace lifecycle, compiler compatibility checks, cleanup, and distribution behavior.

```powershell
feather check app.goose
feather build app.goose
feather run app.goose
feather generate app.goose
```

Current CLI version: `0.17.0`.

The CLI is a thin process orchestrator. It reuses the Milestone 14 source generator for scanning, discovery, enum/dispatcher generation, source transformation, and `.build` sidecar handling. It does not reimplement generator logic, change the HTTP runtime, or modify the Goose compiler.

Verified environment:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
PowerShell 7.6.6
Windows 11, Winsock2 loopback
```

Compile/check/build/run commands require Goose v2026.6. The CLI runs `goose version` before generation and rejects other versions or unresponsive version output; no broader Goose compatibility range is claimed.

## Implementation and layout

The CLI is implemented in PowerShell 7 with no external dependencies. It uses the same Windows script-tool approach as the generator and avoids another native toolchain outside Goose/CLANG64.

```text
tools/feather-cli/
  feather.cmd              Windows command shim
  feather.ps1              CLI entry point
  install.ps1              reproducible local installation
  src/
    FeatherCli.psm1        module entry; loads the existing generator module
    Arguments.ps1          command/option parser and help text
    Compiler.ps1           Goose discovery, version check, captured compiler process, application process
    Workspace.ps1          unique staging, owner metadata, stale recovery, output resolution, safe cleanup
    Commands.ps1           generate/check/build/run orchestration and exit codes
  tests/
    run-unit-tests.ps1     parser, compiler resolution/version, stale cleanup, output resolution, staging tests
    run-integration-tests.ps1  real Goose check/build/run, sidecar, spaces, concurrency, stale recovery, installation
```

`FeatherCli.psm1` imports `tools/feather-generator/src/FeatherGenerator.psm1` and calls `Invoke-FeatherGenerate`. `FEATHER_GENERATOR_ROOT` can point at a different `feather-generator` directory.

## Installation and invocation

### Development mode

From the repository root:

```powershell
.\tools\feather-cli\feather.cmd --help
.\tools\feather-cli\feather.cmd check app.goose --cc $cc
```

Or add `tools\feather-cli` to `PATH` for the current terminal session:

```powershell
$env:Path = (Resolve-Path .\tools\feather-cli).Path + ';' + $env:Path
feather --help
```

The older `tools\feather-generator\feather.cmd` remains available for the two-step generator workflow.

### User installation

`install.ps1` copies the CLI and generator source modules into a destination and creates a launcher under `bin`:

```powershell
pwsh -NoProfile -File .\tools\feather-cli\install.ps1
# or choose a destination:
pwsh -NoProfile -File .\tools\feather-cli\install.ps1 -Destination "$env:LOCALAPPDATA\Feather"
# optionally append <destination>\bin to the user PATH:
pwsh -NoProfile -File .\tools\feather-cli\install.ps1 -AddToUserPath
```

Default destination is `%LOCALAPPDATA%\Feather`. The script creates:

```text
<destination>/
  bin/feather.cmd
  tools/feather-cli/       (script and src module)
  tools/feather-generator/ (src module)
```

The installer does not install Goose, a C compiler, or anything globally unless `-AddToUserPath` is passed. Opening a new terminal is required after a PATH change. The repository does not claim `feather` is globally installed until you run the installer and put `<destination>\bin` on `PATH`. The destination must be outside the repository `tools` directory; in-tree destinations are rejected. Installation outside the repository with spaces in the destination and project paths is covered by the integration test.

`feather.cmd` uses standard Windows batch `%*` argument forwarding. Paths containing spaces work when quoted normally. `cmd.exe` metacharacters/edge cases (`&`, `^`, embedded quotes, empty arguments) are parsed by `cmd.exe` before the batch script and are not fully preserved by `%*`; quote such values explicitly for `cmd.exe` or use the direct PowerShell entry point, which preserves argument boundaries:

```powershell
pwsh -NoProfile -File .\tools\feather-cli\feather.ps1 run app.goose --cc $cc -- "a&b" "a^b"
```

The direct PowerShell path is verified for command separators, metacharacter arguments, and exit-code propagation. The installed copy uses `<destination>\tools\feather-cli\feather.ps1`.

## Direct Goose builds do not generate

Direct:

```powershell
goose build app.goose
```

does **not** invoke the Feather Generator. Generated applications must use the Feather CLI:

```powershell
feather build app.goose
feather run app.goose
feather check app.goose
```

or explicit generation followed by Goose compilation:

```powershell
feather generate app.goose
goose check app.generated.goose
goose build app.generated.goose --cc $cc
```

Existing manual dispatcher applications and explicit facade applications continue to be compiled directly with Goose.

## Commands

### `feather generate`

```text
feather generate <input.goose> [--out <output.goose|directory>] [--force]
feather generate --help
```

Behavior is the Milestone 14 generator behavior, called through `Invoke-FeatherGenerate`: default output beside the input, source-located diagnostics, ownership checks, atomic staged writes, optional `.build` sidecar copy, and `--force` for unrelated output files. The original source is never modified. Summary output matches the generator summary.

### `feather check`

```text
feather check <input.goose> [options]
```

Flow:

1. Resolve and validate the `.goose` input file.
2. Resolve and verify the Goose compiler before generation, including `goose version` support check.
3. Generate into a unique staging location.
4. Run `goose check <generated-root>` with compiler options.
5. Forward captured compiler output.
6. Clean temporary artifacts in `finally` with owner metadata removed last.
7. Return the Goose compiler exit code on compiler failure.

Success prints:

```text
Feather Check
-------------
Source: app.goose
Generator: completed
Goose compiler: completed

Check passed.
```

Generator errors print `Generator: failed` and exit `1` before Goose runs. Goose compiler failures print `Goose compiler: failed (exit code N)` and return Goose's exit code.

### `feather build`

```text
feather build <input.goose> [options]
```

Flow:

1. Resolve and validate the input.
2. Resolve and verify the Goose compiler, including `goose version` support check.
3. Resolve the output target and protect an existing default executable.
4. Generate into a unique staging location.
5. Prepare the transformed root, generated module, and generated `.build` sidecar when present.
6. Run `goose build <generated-root> [goose options] [-o <target>]`.
7. Forward compiler output.
8. Preserve the executable; clean temporary generation artifacts with owner metadata removed last.
9. Verify the expected output exists and report its path.

Success prints:

```text
Feather Build
-------------
Source: app.goose
Generator: completed
...
Goose compiler: completed

Build successful.
Output: build/app.exe
```

Options:

- `--out <exe>` / `-o <exe>`: explicit output path. Relative paths resolve against the invocation directory. Directories are rejected. Explicit output may overwrite an existing file at that path.
- `--goose <path>`: Goose compiler override.
- `--cc <compiler>`: C compiler passed to Goose.
- Safe Goose options before `--` are passed through: `-O0`, `-O1`, `-O2`, `--debug`, `-g`, `--debug-info`, `--stats`, `--offline`, `--update`, `--no-bce`, `--bce-lines`, `--specs`, `--stacks`, `-v`, `--standalone`, `--color`, `--diagnostics`, `--stdlib`, `--stack-reserve`, `-D`.
- Everything after `--` is passed verbatim to `goose build` as an escape hatch.

Default output behavior:

- Without a sidecar `output` setting: `<input directory>/<input stem>.exe`.
- With a `.build` sidecar `output = "name"` setting and no explicit `--out`: Goose's sidecar output setting is preserved and target is `<input directory>/<name>.exe` (unless the name already has an extension).
- If the default target already exists and `--out` was not given, the build fails before generation with an actionable error. Use `--out <exe>` to overwrite explicitly or remove the file.

### `feather run`

```text
feather run <input.goose> [options] [-- <application args...>]
```

Flow:

1. Resolve input and Goose compiler, including `goose version` support check.
2. Generate into a unique staging location.
3. Compile with `goose build` into a unique temporary executable under `%TEMP%\feather-cli-<guid>\app.exe` with ownership metadata.
4. Execute the executable with inherited standard streams.
5. Return the application exit code.
6. Clean staging and the temporary executable in `finally` with safe ordered removal.

`--` separates CLI/compiler options from application arguments. Everything after `--` is passed directly to the executable and is never passed to the generator or Goose:

```powershell
feather run app.goose --cc $cc -- --port 8080 "two words" -x
```

The application runs with the invocation working directory. Runtime stdout/stderr are inherited, so application output is not captured or altered. Compiler output (including the successful `built ...` line and compiler diagnostics) is routed to stderr so application stdout stays clean. Compiler failure prevents execution and returns a non-zero compiler exit code.

There is no graceful application shutdown protocol. On a console Ctrl+C, Windows delivers the console signal to the CLI and application; the CLI cleans temporary files in its `finally` path once control returns after the application stops. A hard kill of the CLI process can leave temporary files; the owner metadata lets the next CLI invocation recover dead workspaces and stale run temp directories. Console Ctrl+C keystroke handling is not automated by the test suite; hard-kill recovery and application-termination cleanup are tested.

## Argument parsing and compiler discovery

Global:

```text
feather --help
feather --version
feather <command> --help
```

- Unknown commands, unknown options, missing source arguments, and multiple source files are rejected with exit code `2`.
- `generate` accepts only `--out`, `--force`, and help.
- `check`, `build`, and `run` accept `--goose`, `--cc`, the safe Goose options listed in help, and the `--` separator.
- `build` additionally accepts `--out`/`-o`.
- `run` does not accept an output option; arguments after `--` belong to the application.
- Empty or missing option values are rejected.
- `--goose`, `--cc`, and build output options may be given only once.
- Paths containing spaces are preserved as single arguments.

Goose compiler discovery order:

1. `--goose <path>` (absolute/relative path or executable name on PATH).
2. `FEATHER_GOOSE` environment variable.
3. `goose` on `PATH`.

The CLI verifies the compiler exists and runs `<goose> version` before generation for `check`, `build`, and `run`. Only Goose v2026.6 is accepted; unsupported versions or unusable `goose version` output fail before generation with actionable error messages. Compiler processes are launched with `System.Diagnostics.ProcessStartInfo.ArgumentList`, not a shell command string, preserving argument boundaries. C compiler selection is delegated to Goose: pass `--cc <path>` or set `GOOSE_CC`.

## `.build` sidecar handling

The generator copies a root `.build` sidecar to the generated root with a generated marker, preserving settings such as:

- `c_sources`
- `c_flags_cc`
- `c_libs_windows`
- `output`

Relative paths inside the sidecar and relative package imports in source must keep their original meaning. Therefore:

- When the input has no `.build` sidecar and no local root-module imports, staging uses a unique hidden directory `.feather-cli-<guid>` inside the input directory. The generator rewrites local package import paths for this cross-directory output, and all generated files are removed afterward.
- When the input has a `.build` sidecar or local root-module imports, cross-directory generation is rejected by the generator. The CLI falls back to unique same-directory artifact names (`<stem>.feathercli<guid>.generated.goose`, `<stem>_feathercli<guid>_generated/`, and generated sidecar) so relative C paths and module imports remain valid. Those staged artifacts are removed after the command.
- Goose is invoked with the input directory as its working directory, preserving relative sidecar paths.
- Original source and original `.build` sidecar are never modified.

`feather build` lets Goose honor the sidecar `output` setting when no explicit `--out` is given. `feather run` always passes `-o` to a temporary executable so the application runs in isolation; other sidecar settings still apply.

Sidecar integration tests cover relative subdirectory sources with spaces, parent-relative C sources, absolute `c_sources` paths, `c_flags_cc`, `c_libs_windows`, output names with spaces and subdirectories, and project directories containing spaces, `&`, `+`, and parentheses. `.build` files remain Goose sidecar syntax; generator and CLI copy them without rewriting relative paths.

## Temporary workspace, recovery, and cleanup

- Each invocation uses a unique GUID workspace/artifact name, so independent concurrent builds do not collide.
- Staging writes `.feather-cli-owner.json` owner metadata with mode, token, owning PID, process start ticks, input path/directory, and stem.
- Before staging, the CLI scans the input directory and `%TEMP%\feather-cli-*` for dead owned staging:
  - A stale workspace is removed only if valid owner metadata matches its token/input directory and the recorded process is gone or its PID start time differs.
  - Active workspaces belonging to another live process are preserved.
  - Legacy/manual `.feather-cli-*` directories without valid owner metadata are never auto-deleted.
  - Stale cleanup removes only generated-pattern files/directories with the Feather Generator marker; unrelated files are preserved, and directories are removed only when empty. Unreadable/locked generated files retain owner metadata for retry.
- Normal cleanup removes generated files first and owner metadata last. If an artifact is locked or removal fails, owner metadata remains for recovery on the next invocation.
- `run` also removes its `%TEMP%\feather-cli-<guid>\app.exe` and owner metadata safely; a locked executable is retried at stale cleanup later.
- Generated `.exe` files from `feather run` are temporary; `feather build` keeps only the final executable.
- Cleanup errors are reported to stderr. If the main operation succeeded but cleanup failed, the CLI returns non-zero rather than claiming success. If the main operation already failed (for example, Goose compiler exit code `7`), cleanup errors do not mask the original non-zero exit code; the stale workspace is recovered on a later invocation after the lock is released.

## Errors and exit codes

| Exit code | Meaning |
| --- | --- |
| `0` | Success. |
| `2` | CLI usage/argument error: missing command, unknown command, unknown option, missing option value, missing source, multiple sources. |
| `1` | Input file error, generator error, missing Goose compiler, workspace/launch error, or cleanup failure after success. |
| Goose compiler exit code | Returned on Goose `check`/`build` failure (normally `1`). |
| Application exit code | Returned by `feather run` after the application exits (including non-zero values and termination codes). |

Application exit codes can numerically coincide with CLI usage errors (`1`, `2`); the command context identifies the source. No false success message is printed on failure.

Diagnostics:

- Generator diagnostics keep original source path/line/column format.
- Goose compiler diagnostics are forwarded with the generated root/module paths Goose actually compiled. The generated root preserves original source line numbers, and generated dispatcher branches contain `// source: <file>:<line>:<col>` comments, but the CLI does **not** automatically remap Goose compiler diagnostics to original files/columns.
- Exact limitation from audit: a Goose error on a rewritten root line (for example, a line containing `feather::create()` rewritten with generated generic arguments) has a **shifted column** relative to the original source; an error in a generated dispatcher call points at `dispatchers.goose` line N while the original route registration is only recorded in the preceding `// source:` comment. Rewriting paths/columns without a full coordinate map would fabricate positions, so generated paths and locations are reported honestly.

## Tests

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
pwsh -NoProfile -File tools/feather-cli/tests/run-unit-tests.ps1
pwsh -NoProfile -File tools/feather-cli/tests/run-integration-tests.ps1 -Cc $cc
```

Integration tests use real Goose `check` and `build` invocations, execute built/generated applications, cover `.build` C flags/linker settings/output naming, relative/absolute sidecar paths with spaces, runtime argument and stream forwarding, non-zero application exit codes, paths with spaces and special-character directories, compiler override with spaces, Goose version detection rejection, concurrent builds, failed generation/compilation cleanup, application termination cleanup, hard-kill stale workspace recovery, active workspace preservation, cleanup-failure exit-code preservation and recovery, and installation outside the repository. The direct PowerShell launcher is also tested with `&`/`^` application arguments. The run-termination test kills the application process after it is ready and verifies cleanup; it does not simulate a console Ctrl+C keystroke.

The integration script uses ports `18086` (run termination) and `18087` (stale recovery server) and removes its temporary directories and executables.

## Known limitations

- Restricted generator source subset remains; see `docs/generator.md`.
- Goose v2026.6 is the only verified/supported compiler version; the CLI rejects other versions until they are explicitly tested and enabled.
- No package manager, dependency manager, `feather init`, scaffolding, plugins, watchers, hot reload, dev-server supervisor, browser opening, or deployment tooling.
- No graceful shutdown protocol; Ctrl+C relies on console delivery and finally cleanup. Hard-killed CLI staging is recovered on the next invocation, but a still-running child application must exit independently before its %TEMP% executable directory can be removed.
- No automatic Goose diagnostic remapping; transformed-line columns can differ and module errors name generated dispatcher lines.
- Legacy `.feather-cli-*` directories without owner metadata are not auto-deleted.
- Windows PowerShell 7 target only; no WSL dependency. Batch shim `%*` forwarding has `cmd.exe` special-character/empty-argument limitations; use quoted batch arguments or the direct PowerShell entry point.
- Bare `import feather;` is verified unsupported with Goose v2026.6 (cannot find module feather). Applications must declare the package source explicitly, for example `import feather from "../src";` or `import feather from "./feather";`. A local package directory workflow is tested; remote git package publishing is not tested or claimed.
- No performance SLA is claimed.
