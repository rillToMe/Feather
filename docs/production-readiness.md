# Feather Production Readiness Audit

Milestone 16 audit and hardening of the Feather source generator, CLI, workspace lifecycle, Goose compiler integration, `.build` sidecar handling, and installation workflow.

Environment verified:

```text
Windows 11, PowerShell 7.6.6
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
Winsock2 loopback
```

Scope boundary: HTTP runtime architecture, Goose compiler, public HTTP APIs, and unrelated framework features were not changed. Only `tools/feather-cli/`, `tools/feather-generator/` tests, and documentation/tests were hardened.

## Findings summary

| ID | Severity | Area | Finding | Status |
| --- | --- | --- | --- | --- |
| F1 | High | Workspace lifecycle | Hard-killed/interrupted CLI left generated staging and `%TEMP%\feather-cli-*` run directories with no recovery path. | Fixed |
| F2 | High | Workspace cleanup | Recursive cleanup could delete owner metadata/module files before failing on a locked artifact, leaving an unowned orphan workspace. Discovered by the F1 cleanup-failure regression. | Fixed |
| F3 | Medium | Compiler compatibility | CLI accepted any executable named `goose` without checking version; unsupported compilers could reach generation/compilation with opaque errors. | Fixed |
| F4 | Medium | Compiler diagnostics | Goose diagnostics are not remapped to original source locations. Root lines are preserved, but transformed-line columns shift and module errors point at the generated dispatcher call line. | Investigated; documented limitation |
| F5 | Medium | CLI argument handling | Windows `.cmd` shim `%*` forwarding does not preserve some `cmd.exe` metacharacter arguments (`&`, `^`, embedded quotes) or empty arguments when invoked without explicit quoting. | Documented; direct PowerShell launcher verified as workaround |
| F6 | Low | Installation | `install.ps1` allowed installing into the repository `tools` tree (the earlier whole-directory copy could recurse; current selective copy still allowed a confusing in-tree destination). | Fixed |
| F7 | Low | Package imports | Bare `import feather;` was previously untested; Goose v2026.6 cannot resolve it. | Verified and documented; still requires explicit package source path |
| F8 | Low | Generator reliability | Existing tests did not cover BOM/CRLF preservation, malformed/incomplete source diagnostics, or several scanner edge cases. Audit found no transformation defect in these cases. | Regression coverage added |
| F9 | Low | Sidecar/path handling | Existing tests covered only a same-directory relative C source. Audit found no defect for relative parent/subdirectory or absolute C sources, spaces/special characters, flags, libraries, or output names. | Regression coverage added |
| F10 | Low | Process interruption | Console Ctrl+C keystroke is not automated; hard termination recovery and cleanup-failure recovery are tested. | Hardening + documented limitation |

## Finding details

### F1 — Interrupted CLI left no recovery path (High, fixed)

Reproduction before fix:

1. Run a server application with `feather run server_app.goose --cc $cc`.
2. Wait until the HTTP port is ready.
3. Force-kill the CLI `pwsh` process (simulating hard termination or a lost terminal).
4. Kill the application process.
5. Observe `.feather-cli-<guid>` in the source directory and `%TEMP%\feather-cli-<guid>`.
6. Run `feather check` again; stale artifacts were not detected or removed.

Root cause: cleanup existed only in command `finally` blocks. Forced termination bypasses `finally`; no ownership metadata or stale-workspace scan existed.

Fix:

- New staging writes `.feather-cli-owner.json` metadata containing schema, mode (`workspace`, `same-dir`, `run-temp`), random token, owning PID, owning process start ticks, input path, input directory, and stem.
- Before staging, `Remove-FeatherStaleStaging` scans the input directory and `%TEMP%\feather-cli-*`:
  - A workspace is stale only when valid owner metadata matches its directory token/input directory and the owning process identity is gone or its PID was reused (start ticks differ).
  - Active workspaces owned by another live process are never deleted.
  - Workspaces without valid owner metadata (including legacy/manual directories) are left untouched.
  - Stale cleanup removes only entries that exist in the generated naming pattern and carry the Feather Generator marker. Unrelated user files are preserved; the directory is removed only when empty.
  - Metadata stem/path validation prevents metadata from targeting paths outside the input directory.
- Same-dir fallback metadata is stored as `.feathercli-<token>.owner.json`; stale matching root/module/sidecar artifacts are removed by token with marker checks.
- Run temporary directories use the same ownership metadata and stale scan; locked active `app.exe` files are left for a later retry.

Regression tests: CLI unit stale/active/safety test; integration hard-kill recovery, active workspace preservation, and cleanup-failure recovery.

### F2 — Cleanup could orphan locked artifacts (High, fixed)

Reproduction discovered while testing F1 cleanup failure:

1. Start `feather check` with a fake Goose compiler that waits, then fails with exit code 7.
2. While the generated root exists, hold it open with `FileShare.None` in the test process.
3. Let the compiler finish; the CLI reports cleanup failure.
4. Before the fix, recursive cleanup could delete module files and owner metadata before failing on the locked root, leaving an unowned workspace that the next invocation could not rediscover.

Root cause: generic recursive `Remove-Item` is unordered relative to owner metadata; marker reads also treated an unreadable locked file as "not generated".

Fix:

- Normal workspace cleanup removes known generated files/directories first and removes owner metadata only if all generated removals succeed.
- Same-dir backup cleanup follows the same owner-last rule.
- Stale cleanup uses a tri-state marker check (`Match`, `Mismatch`, `Unreadable`): unreadable generated paths keep owner metadata for retry; readable non-marker files are preserved as unrelated.
- Run temp cleanup removes `app.exe` first and removes metadata/directory only on success.
- Cleanup failure does not overwrite an earlier non-zero exit code (verified: compiler exit code 7 preserved; next invocation recovers the stale workspace after the lock is released).

### F3 — No Goose compiler version validation (Medium, fixed)

Reproduction before fix: any executable path passed via `--goose`/`FEATHER_GOOSE` or found on `PATH` was accepted without invoking `goose version`; a wrong/older compiler would proceed to generation and fail later with compiler-specific diagnostics.

Fix:

- CLI now runs `<goose> version` before generation for `check`, `build`, and `run`.
- Output parsing requires the documented line shape `goose v2026.6 (runtime ...)`.
- Only Goose `v2026.6` is accepted. Unparseable output, non-zero `version` exit, and other versions fail before generation with actionable messages.
- `feather generate` does not require Goose and does not run the version check; generated code is still documented as verified only with Goose v2026.6.

Regression tests: unit parser/actual-version test; integration fake `goose v2026.5` rejection and fake failing `version` without running generation.

### F4 — Diagnostics mapping limitation (Medium, documented, not blindly remapped)

Investigated two concrete cases:

1. Error on a transformed line: source line `let app = feather::create(); let x: i64 = "bad";` is rewritten to include generated generic arguments. Goose reports the generated path and a **shifted column** on that line because the inserted `<__feather_generated::Handlers, __feather_generated::Middlewares>` changes the line length.
2. Handler signature mismatch inside generated dispatcher: Goose reports the generated module file line for `HomeHandler(req, res);`; the original route registration is only recoverable from the preceding `// source: app.goose:<line>:<col>` comment, not from Goose's line/column.

The generator's source map is a line-preserving transformed root plus source comments, not a column-accurate coordinate map. The CLI does not parse compiler text/JSON and does not rewrite compiler diagnostics. Rewriting only paths or line numbers would fabricate positions and could mismatch Goose's displayed source snippet.

Current behavior: compiler output is forwarded verbatim with generated root/module paths and honest line/column values. Generated root line numbers match original lines; dispatcher branches carry source comments. CLI docs state this limitation instead of claiming automatic remapping.

### F5 — Batch shim special-character arguments (Medium, documented)

Verified reproduction:

```powershell
.\tools\feather-cli\feather.cmd --version a&b
```

`cmd.exe` interprets `&` before the batch script receives it; other cases lose `^`, embedded quotes, or empty arguments when passed from PowerShell without explicit quoting. Explicitly quoting inside the batch boundary works, and the direct PowerShell entry point preserves all boundaries:

```powershell
pwsh -NoProfile -File .\tools\feather-cli\feather.ps1 run app.goose --cc $cc -- "a&b" "a^b"
```

The direct launcher was verified to forward `&`, `^`, `--`, and exit codes. Fixing the `.cmd` boundary completely would require a native launcher or PowerShell execution policy outside the project scope; the limitation and workaround are documented and tested.

### F6 — Install destination guard (Low, fixed)

`install.ps1` now rejects destinations inside the repository `tools` directory, preventing accidental in-tree/nested installations. Installation to an external path with spaces was verified end-to-end: copied CLI + generator modules, `check`, `build`, and `run` worked using a project-local copied `feather` package directory, independent of the repository tool modules.

### F7 — Bare `import feather;` verification (Low, documented)

Verified with Goose v2026.6 (with and without `--offline`): `import feather;` alone fails with:

```text
error: cannot find the module feather, looked for
    <project>/feather.goose
    <goose>/stdlib/feather.goose
```

Feather remains a local package directory; the supported root declaration is:

```goose
import feather from "<relative or absolute path to Feather src directory>";
```

The installed-CLI integration test also verifies a project-local package directory copy declared as `import feather from "./feather";`. Bare import is not claimed or implemented; Goose has no registry/package-install workflow used by this repository for `feather`.

### F8 — Generator reliability coverage (Low, tests added)

Audited scanner/discovery/generator behavior and added regression tests for:

- Nested block comments, escaped/raw strings, character quotes, `#`, tabs/vertical-tab/form-feed whitespace, escaped route paths, and same-line comments.
- Malformed/incomplete inputs: empty file, missing main, unclosed brace/paren/bracket, unmatched brace, unterminated string/raw string/comment, bare CR, missing app binding, no routes, invalid UTF-8; all report source-located diagnostics and leave no generated artifacts.
- UTF-8 BOM, CRLF preservation, exact original line count, unrelated lines byte-for-byte unchanged, and sidecar BOM/CRLF preservation.

No generator bug was found in these cases; the implementation was not rewritten.

### F9 — Sidecar and path coverage (Low, tests added)

Verified through CLI integration:

- Sidecar `c_sources` relative subdirectory with spaces, parent-relative paths, and absolute paths.
- `c_flags_cc`, `c_libs_windows`, `output` preserved; output with spaces and subdirectories.
- Project directory containing spaces, `&`, `+`, and parentheses while using relative CLI arguments.
- Goose invoked with input directory as working directory; run temporary output still honors sidecar C/link settings.

No sidecar staging defect was found; coverage was previously narrower.

### F10 — Ctrl+C and process termination (Low, documented)

Normal execution cleanup remains in PowerShell `finally` blocks; console Ctrl+C sends the console signal to both CLI and application. Automated tests cover hard termination of the CLI followed by stale recovery, application process termination cleanup, and cleanup failure preserving the earlier exit code. A real console Ctrl+C keystroke is not automated; no graceful server shutdown architecture was added.

## Goose compatibility findings

- Only Goose `v2026.6 (runtime 7dae532b125a)` is installed in the verified environment; older/newer Goose binaries were not available for testing. No broader compatibility range is claimed.
- CLI enforces exact `v2026.6` by running `goose version`; `v2026.5` fake compiler and non-responsive `version` are rejected with actionable messages.
- Generator output shape, facade calls, `.build` sidecar behavior, and run/build execution remain verified only with Goose v2026.6.
- Milestone 16 `feather --version` reported `0.16.0` (current Milestone 17 CLI version is `0.17.0`; see `docs/cli.md`); Goose version is reported by Goose itself and checked during compiler-backed commands.

## Validation

Run during Milestone 16:

- Feather CLI unit tests: 13 passed.
- Feather CLI integration tests: 19 groups passed (help/version, generate, check, compiler version detection, build, failed builds, sidecar, sidecar spaces/absolute paths, run, run termination, stale recovery/active protection, cleanup failure/exit-code preservation, paths with spaces, concurrent builds, installation, cleanup).
- Generator unit tests: 24 passed.
- Generator integration tests: 6 passed.
- Existing Goose checks, 7 Goose test suites, 9 non-server examples, 6 server builds, strict C transport test, and router/REST/facade/reliability integrations: passed.
- `git diff --check`: passed.
- Temporary artifacts removed; no Git commit created.

## Remaining limitations and risks

- Console Ctrl+C keystroke is not automated; PowerShell interruption cleanup is best-effort, with stale recovery on the next invocation.
- Hard killing the CLI does not terminate the child application automatically; the application process must end independently, and stale run temp cleanup can retry after an executable lock releases.
- Legacy/manual `.feather-cli-*` directories without owner metadata are never auto-deleted.
- Automatic Goose diagnostic remapping is not implemented; generated paths/line numbers are reported honestly.
- `.cmd` shim retains normal `cmd.exe` special-character/empty-argument limitations; use direct PowerShell invocation when needed.
- `import feather;` without a package source remains unsupported with Goose v2026.6; explicit path package declaration is required.
- Only Goose v2026.6 is verified; newer Goose versions are rejected until explicitly tested and enabled.
- No package manager, dependency manager, scaffolding, watcher, hot reload, graceful shutdown, new HTTP behavior, or compiler changes were introduced.
