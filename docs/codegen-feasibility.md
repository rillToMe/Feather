# Feather Build-Time Code Generation Feasibility Study

Status: feasibility study only. No generator, production source, public API, tests, examples, or PRD changes were made. All experiments were isolated and temporary probe files were removed.

Tested target:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
Windows 11, Winsock2
```

Status labels used below: **VERIFIED** (compiled/run probe), **DOCUMENTED** (Goose documentation or installed source), **PROPOSED** (design not yet implemented/tested), **UNKNOWN** (not established).

## 1. Executive Summary

**Final decision: CONDITIONAL GO.** Feather can hide handler/middleware enums and dispatchers from developer source through an external build-time source generator plus a Feather CLI wrapper, without changing the Goose compiler. It cannot do so through plain `goose build app.goose` directly on unchanged source without a compiler change.

The target developer source:

```goose
let app = feather::create();
app.get("/", HomeHandler);
app.listen(3000);
```

can be kept in the developer source only if Feather's command wraps Goose:

```text
feather build   -> generate transformed root + generated module -> goose build -> map diagnostics -> clean
feather run     -> generate transformed root + generated module -> goose run   -> map diagnostics -> clean
```

or if the developer runs a two-step workflow such as `feather generate` followed by `goose build` on the generated root. Both are feasible without compiler modification. Direct `goose build app.goose` remains **NO-GO** for the unchanged target source because Goose has no pre-build hook, no source macros, and its `.build` sidecar accepts only native-C/link/output keys.

Additional conditions:

- **VERIFIED:** A generated Goose module can compile next to the root, call named handlers defined in root or imported modules/packages, and be driven by existing `Router`/dispatcher APIs. A hand-produced generated enum plus handler and middleware dispatcher compiled, built, and ran successfully with Feather.
- **VERIFIED:** Generated code can see declarations loaded by the root (Feather types, facade types, root handlers, namespaced module handlers) without adding imports to the generated module, although root imports must exist in the root. Imports may also be appended at the end of the root; this supports line-preserving source transformations.
- **VERIFIED:** Goose accepts only one root file per command; multiple files are rejected with `multiple input files given`. Generated code must be connected through an `import` from one root, not passed as a second compiler input.
- **DOCUMENTED:** Goose's standard library `os` module has file/directory APIs but no subprocess execution in v1. A CLI capable of invoking `goose build`/`goose run` requires a wrapper script, a native launcher, or process-spawn FFI; a pure-Goose CLI cannot orchestrate Goose without an external launcher. This is a packaging decision for implementation, not a code-generation blocker.
- **VERIFIED:** A temporary hidden generated root beside the original source preserves relative import resolution; copied root sidecars use `<generated-stem>.build` and compiled correctly in a probe.
- **VERIFIED:** `goose check --diagnostics json` reports generated-file paths/lines and related call-site information. A generator can maintain a source map from generated spans to original registration lines.
- **DOCUMENTED / VERIFIED:** The target handler body API (`res.send`, `feather::create`) still requires the Request/Response facade and namespaced create API from the prior feasibility study. Code generation alone hides enum/dispatcher plumbing; it does not by itself provide `res.send`.
- **DOCUMENTED / VERIFIED:** Existing Goose token/parser inspection options (`--tokens`, `--dump`) are compiler-internal options. `--tokens` omits comments and distinguishes strings, but has no source-position metadata; `--dump` prints a whole-program canonical form. A generator should use a restricted source lexer/scanner and compile generated output for authoritative validation rather than depend on internals.

Recommended architecture: a deterministic external generator that parses a deliberately restricted route-registration subset, emits one internal namespaced Goose module containing enums and dispatchers, transforms a temporary copy of the root in place while preserving line count, copies any root sidecar, invokes Goose, remaps generated diagnostics back to original source, and cleans temporary files. Ship `feather build` / `feather run` as the primary workflow, with `feather generate` as a debugging/CI fallback.

## 2. Verified Goose Capabilities

### 2.1 Execution and language constraints relevant to codegen

- **VERIFIED:** Function values are compile-time only and cannot be stored in runtime arrays, structs, variables, or returned. The previous feasibility study proved `app.get("/", HomeHandler)` can bind a generic function argument but cannot retain it for later dispatch. Codegen must replace route handler arguments with enum tags and generate the dispatcher.
- **VERIFIED:** Generic containers parameterized by function values do not solve the problem: `Holder<Home>` can be constructed, but `Holder<Home>` cannot be passed to `fn run<F>(h: const Holder<F>&)` to recover and call `F`. Chained builder inference fails on the second registration.
- **VERIFIED:** Enum tags plus a compile-time dispatcher function value are a working architecture. Feather's existing `Router<H, M>` stores enum tags, and `dispatch_request(..., HandlerF, MiddlewareF)` calls the dispatchers.
- **VERIFIED (prior study):** `Request` can hold borrowed references to `HttpRequest`/`RouteParams`; `Response` must hold `HttpResponse` by value for safe mutation (a reference-holding `Response` failed borrow checking when header mutation could shrink storage). Generated dispatchers should use these facade types once they exist.
- **VERIFIED (prior study):** Untyped handler parameters (`fn HomeHandler(req, res)`) work as generic function values when the generated dispatcher calls them with concrete `Request&`/`Response&` values.
- **VERIFIED (this study):** A generated module in the same directory as the root can call a root-level handler, a namespaced handler from an imported module, and a handler from an imported package. Probes produced `42`, `7`, and `19` respectively.
- **VERIFIED:** A generated module does not need its own `import feather;` to use `HttpRequest`, `HttpResponse`, `RouteParams`, `HandlerResult`, or facade declarations if the root imports the package/facade module. The whole program shares the non-namespaced declarations, and a generated module can reference a namespaced facade declared in a module imported by root.
- **VERIFIED:** A generated module imported by the root can call generated namespaced enums/dispatchers from root code. Namespace qualification prevents generated symbols from colliding with ordinary user names, though Goose has no privacy and generated declarations remain technically visible.
- **VERIFIED:** `import` statements may be appended after declarations in a root file. A late-import probe compiled and ran. This allows transformed roots to append `import __feather_generated;` without shifting original source line numbers.
- **VERIFIED:** A hidden generated root filename beside the original source (`.feather_generated_app.goose`) compiled and ran with same-directory imports intact.
- **DOCUMENTED:** Goose has no general source macro or preprocessor system. Compile-time facilities are limited to generics, static function values, `const for`, `const if`, `const assert`, `embed_file`, and `--include` for generated C headers. None runs an external generator before typechecking.

### 2.2 Go code-generation output syntax probes

Hand-produced output using the verified architecture compiled and ran:

```goose
namespace __feather_generated;

enum Handlers { Home, About }
enum Middlewares { Logger }

fn dispatch(
    handler: Handlers,
    request: HttpRequest&,
    params: const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    var req = feather::Request { params: params, raw: request };
    var res = feather::Response { raw: copy(response) };
    if handler == Handlers.Home {
        HomeHandler(req, res);
    } else if handler == Handlers.About {
        AboutHandler(req, res);
    } else {
        return HandlerResult.Error;
    }
    response = copy(res.raw);
    return HandlerResult.Ok;
}

fn middleware(
    tag: Middlewares,
    phase: MiddlewarePhase,
    request: HttpRequest&,
    response: HttpResponse&
) -> MiddlewareAction {
    if tag == Middlewares.Logger {
        return LoggerMiddleware(phase, request, response);
    }
    return MiddlewareAction.Continue;
}
```

- **VERIFIED:** The generated dispatcher was used with actual Feather `Router`, `dispatch_request`, `HttpRequest`, `HttpResponse`, `RouteParams`, and temporary facade definitions. `goose check`, `goose run`, and `goose build --cc <clang64> -o generated_app.exe` all passed. Output was `true 200 Welcome to Feather! logged=yes`.
- **VERIFIED:** Direct handler calls (`HomeHandler(req, res)`) from generated code worked; no framework `invoke` helper is required for dispatch. A helper can still be used if the facade chooses one.
- **VERIFIED:** Generated middleware dispatcher calls a named middleware function and propagates its `MiddlewareAction`; a `Before` phase setting `X-Logged: yes` was observed.
- **PROPOSED:** Using `if` chains instead of `match` in generated dispatchers is the conservative choice because existing Feather code already uses enum equality chains and the probe verified them. A `match` form may compile but was not chosen as the baseline.

### 2.3 Verified commands and observed results

| Command | Result |
| --- | --- |
| `goose check app.goose` on generated-module probe | exit 0 |
| `goose run app.goose` on generated-module probe | `true 200 Welcome to Feather! logged=yes` |
| `goose build app.goose --cc E:\Tools\msys2\clang64\bin\clang.exe -o generated_app.exe` | built; run printed `true 200 Welcome to Feather! logged=yes` |
| `goose check .feather_generated_app.goose` | exit 0 |
| `goose run .feather_generated_app.goose` | `true 200 Welcome to Feather!` |
| `goose check app.goose gen.goose` | exit 1: `multiple input files given` |
| `goose --tokens lex_sample.goose` | comments omitted; route-like text inside a string appeared as one `string literal` token |
| `goose --dump token_sample.goose` | printed root and transitive Feather declarations as canonical source, without source positions |
| `goose check --diagnostics json app.goose` with bad generated call | JSON recorded generated file/line and related root call sites |
| `goose build --dry-run app.goose` with sidecar key `pre_build` | exit 1: `unknown key pre_build`; listed allowed C/link/output keys |
| `goose build __gen_app.goose --cc ... -o __gen_app.exe` with copied sidecar `__gen_app.build` | built and printed `42` |
| Namespaced module/generated-module probe | `goose check` exit 0; run printed `7` |
| Package handler/generated-module probe | `goose check` exit 0; run printed `19` |

## 3. Goose Build System Investigation

### 3.1 `goose build` and `goose run`

- **DOCUMENTED / VERIFIED:** `goose build file.goose` parses the root file, imports its dependency graph, generates C under `GOOSE_HOME/build/prog/<name>-<hash>/`, compiles that C with the selected C compiler, links runtime/package native parts, and writes an executable beside the root unless `-o` is given. `-o`, `--cc`, `--debug`, `--diagnostics json`, `--offline`, `--dry-run`, `-v`, and pass-through options are available.
- **DOCUMENTED / VERIFIED:** `goose run file.goose` uses the same frontend/import graph and runs an in-process/TinyCC build. It is not suitable for programs using `thread_fn` without `goose build`; Feather's existing target uses `goose build` for server binaries.
- **DOCUMENTED:** Both commands accept exactly one root file. **VERIFIED:** A second file argument yields `multiple input files given`; there is no multi-root invocation.
- **DOCUMENTED:** Only the root file declares package sources (`import name from "...";`). Other files use `import name;` requirements. **VERIFIED:** A generated non-root module can reference symbols from the root and root-loaded modules/packages without its own package declaration or import, as long as the root imports them.
- **DOCUMENTED / VERIFIED:** Goose has no hook that runs a generator before parsing or typechecking. `.build` sidecar keys are limited to C sources/headers/flags/libraries/dylibs/cmake/output/exclude/main-thread settings. A `pre_build` key was rejected as unknown.

### 3.2 `.build` sidecars

- **DOCUMENTED / VERIFIED:** A root file `foo.goose` uses `foo.build`. A generated root with a different basename needs a matching generated sidecar basename. Copying `app.build` to `__gen_app.build` worked for a probe with `c_sources = ["add.c"]`; the generated root built and ran.
- **DOCUMENTED:** Sidecars cannot hold Goose source generation rules, pre-build commands, output-goose-file templates, or compiler invocation hooks.
- **DOCUMENTED:** `--include header.h` injects C headers into generated C only; it cannot express Goose enum/dispatcher declarations or call Goose handler functions from C.
- **DOCUMENTED / VERIFIED (prior study):** C invoked from Goose cannot call Goose exports before returning, and native C threads cannot call Goose handlers. C-side codegen is therefore not an alternative path for dispatching Goose handler functions.

### 3.3 Compiler invocation and generated C

- **DOCUMENTED:** `goose -o out.c app.goose` emits program C; `--dry-run` prints build/link commands; `--diagnostics json` gives structured diagnostics. These are useful to a wrapper, not a source-generation hook.
- **DOCUMENTED:** Generated C intermediates go under `GOOSE_HOME`; an external generator does not need to manage C output directly unless building custom tooling.
- **DOCUMENTED:** `goose format` parses `.goose` files and can rewrite them in standard layout. It is not a source-to-source AST transformer and offers no hooks for inserting generated declarations.
- **DOCUMENTED / UNKNOWN:** Goose LSP exposes editor analysis over stdin/stdout, but it does not execute generators or alter compiler inputs. Using it as a parser backend for a build tool is not documented as a stable API (UNKNOWN).

### 3.4 Temp source and invocation from a wrapper

- **VERIFIED:** A wrapper can create a hidden generated root beside the source, append an import to a generated module, invoke `goose build` with `-o`, and delete temporary files afterward. The path/import behavior and sidecar behavior were verified manually; the wrapper process itself was not implemented.
- **VERIFIED (stdlib inspection):** `stdlib/os.goose` has `read_file`, `write_file`, `write_file_atomic`, `append_file`, `delete_file`, `rename_file`, `make_dir`, `list_dir`, `arg`, and environment access. **DOCUMENTED:** `docs/stdlib.md` states subprocesses and networking are not in v1. A pure-Goose binary cannot call `goose build` without additional C/FFI or an external launcher.
- **PROPOSED:** For Windows-first implementation, a small PowerShell/batch/compiled launcher may invoke a Goose-written generator and then invoke `goose`; cross-platform packaging is UNKNOWN and needs an explicit decision. A C sidecar launcher would add platform code outside Feather's transport-only C boundary, so that choice should be deliberate.

## 4. Source Parsing and Handler Discovery

### 4.1 Reliable parsing options

- **DOCUMENTED / VERIFIED:** `goose --tokens file.goose` emits lexical tokens and omits comments; string literals are distinguished from identifiers and punctuation. It does not print byte/line/column positions. It is listed under compiler-internals options, not a public stability guarantee.
- **DOCUMENTED / VERIFIED:** `goose --dump` prints parsed program source, including transitive imports, in canonical form, without source spans. `--parse`, `--check`, `--dump-file`, and `--roundtrip` are also compiler-internals options.
- **DOCUMENTED:** Goose's grammar has comments, escaped strings, nested blocks, generic syntax, namespaces, and declarations; expanding regexes over raw text is not reliable for arbitrary Goose code.
- **PROPOSED:** The generator should implement a small position-tracking lexer for the restricted target subset, recognize only supported registration statements, preserve all other bytes, and reject unsupported syntax with a source location. Generated output should be checked by Goose as the authoritative parser/typechecker.
- **UNKNOWN:** Whether an external generator should depend on `goose --tokens` for cross-version compatibility. It is useful for probing and testing, but relying on compiler internals creates coupling to Goose v2026.6.

### 4.2 Handler discovery matrix

| Construct | Feasibility / generator behavior | Status |
| --- | --- | --- |
| Top-level named handler in root, unqualified `HomeHandler` | Copy the identifier expression into generated dispatch call; compiler resolves it. | VERIFIED |
| Named handler in imported non-namespaced module | Generated module can call it once root imports the module. | VERIFIED |
| Namespaced handler `handlers::HomeHandler` | Copy qualified identifier; generated module can call it; root import loads the namespace. | VERIFIED |
| Handler from imported package `hpkg::HomeHandler` | Copy qualified identifier; root package import makes it visible; generated module probe printed `19`. | VERIFIED |
| Multiple HTTP methods and routes | Map `get`/`post`/`put`/`patch`/`delete`/`head`/`options` to existing `Router` methods; generated enum dispatches distinct handlers. | VERIFIED (router methods) / PROPOSED (generator mapping) |
| Duplicate registrations | Existing router detects route conflicts at registration and returns `RouterError.DuplicateRoute`. Codegen can preserve the runtime result; full static duplicate detection would duplicate route-pattern normalization and risks divergence. Exact literal duplicates could be an optional early check. | DOCUMENTED / PROPOSED |
| Handler with wrong signature | Generated dispatcher call produces a Goose compile error. Generator should map that generated-file diagnostic back to the original route line. Optional early arity checks are possible but cannot replace Goose typechecking for imported handlers. | VERIFIED (compiler error path) / PROPOSED (mapping) |
| Handler from another module/package | Supported through identifier pass-through and root imports; no need to parse the handler module unless early diagnostics are desired. | VERIFIED |
| Generic handler with explicit `<T>` parameters | Not part of the initial supported subset; generated call may fail if `T` cannot be inferred. Reject or report generated diagnostic. Implicitly generic handlers with untyped `req, res` are supported and verified. | PROPOSED / VERIFIED (untyped) |
| Overloaded handler name | Goose passes all overloads when a function name is used as a function value. Whether a generated concrete call resolves cleanly needs explicit support/testing; initial version should document/reject ambiguous cases and rely on compiler diagnostics. | UNKNOWN |
| Local/nested handler inside `main` or another function | The generated module cannot see nested local functions. Generator should reject handlers that are not top-level/import-visible, or map the resulting compiler error. | PROPOSED |
| Handler stored in a variable/alias | Goose function values cannot be stored as runtime values; outside supported subset. | VERIFIED constraint / PROPOSED rejection |
| Dynamic handler expression (`handlers[i]`, conditional) | Not supported by Goose runtime function values and not part of target syntax; reject. | PROPOSED |
| Named middleware passed to `app.use(LoggerMiddleware)` | Generate middleware enum and dispatcher; generated middleware dispatcher call with a named function compiled and ran (probe used raw `MiddlewarePhase`, `HttpRequest&`, `HttpResponse&`). Proposed middleware public signature still needs API design. | VERIFIED (shape) / PROPOSED (public signature) |
| Dynamic/conditional route registration | Initial generator should reject registrations outside direct top-level statements in `main`, and reject non-literal path/handler expressions. | PROPOSED |

### 4.3 Initial supported generator subset

The following restrictions are **PROPOSED** for the first version and make source analysis tractable without parsing the entire language:

1. One app binding in `main`, initialized directly from `feather::create()` (after the facade API exists).
2. Direct calls in `main` body only, not inside `if`, loops, nested blocks, helper functions, or conditionals:
   - `app.get("/literal", Handler)`
   - `app.post(...)`, `app.put(...)`, `app.patch(...)`, `app.delete(...)`, `app.head(...)`, `app.options(...)`
   - optional later: `app.listen(...)`, `app.listen_config(...)`
3. Path argument is one string literal; handler argument is one identifier or namespace-qualified identifier. Escapes are preserved in the generated route call and decoded only if needed for duplicate checks.
4. Optional `app.use(Middleware)` calls with a literal/qualified identifier and no dynamic arguments.
5. Handler/middleware identifiers must resolve to functions visible from the root scope. Root, imported modules, and packages are passed through unchanged; nested/local/ambiguous cases are rejected by compiler diagnostics or pre-check.
6. No support initially for multiple app instances, app aliases, dynamic paths, path expressions, handler overload disambiguation, or registrations generated inside loops.
7. Existing route validation and duplicate-shape behavior remain owned by Feather's router. Codegen must not reimplement route matching semantics.

## 5. Proposed Generator Architecture

### 5.1 Components

1. **Input scanner/transformer (PROPOSED):**
   - Lexes the root Goose source with comments/string awareness and byte offsets.
   - Locates supported route/use/listen calls inside the app's `main`.
   - Records a source span for every rewritten call/argument (line, column, original text).
   - Rewrites only the relevant call expressions/arguments in a temporary root copy, preserving line count.
   - Collects unique handler symbols and middleware symbols in deterministic first-seen order.
   - Emits one generated Goose module in the same directory as the source root, with a unique internal filename and `namespace __feather_generated;` (or a per-build hashed namespace to avoid collisions).

2. **Generated Goose module (VERIFIED shape):**
   - Enum variants for unique handlers and middleware, e.g. `Handler0`, `Handler1`, `Middleware0`.
   - A handler dispatcher matching Feather's `HandlerF` signature:
     `(handler, HttpRequest&, RouteParams const&, HttpResponse&) -> HandlerResult`.
   - The dispatcher constructs facade `Request`/`Response` values, calls the selected handler directly, publishes the response copy back on success, and returns `HandlerResult.Ok`/`Error`.
   - A middleware dispatcher matching Feather's `MiddlewareF` signature:
     `(middleware, MiddlewarePhase, HttpRequest&, HttpResponse&) -> MiddlewareAction`.
   - A no-op middleware dispatcher when no `app.use` exists; an enum placeholder variant avoids relying on empty enums.
   - The generated root gets `import __feather_generated;` appended at the end (line-count preserving), and route calls are rewritten to generated enum tags; `app.listen(port)` is rewritten to pass generated handler/middleware dispatchers.

3. **Compiler driver (PROPOSED, CLI orchestration requirement documented):**
   - Builds the argument list for `goose build`/`goose run`/`goose check`.
   - Passes `--cc`, `-o`, `--debug`, `--diagnostics json`, etc.
   - Copies/constructs the generated root sidecar if the original root has one; cleans temporary root, sidecar, and generated module in a `finally` path.
   - Parses Goose diagnostics, maps generated file/line/col to original source span, and reports original file/line where possible.

4. **Generated output invariants (PROPOSED):**
   - Deterministic output for identical inputs/options.
   - Generated declarations namespaced and prefixed to avoid collisions.
   - Generated module depends only on root-loaded Feather/facade declarations and handler symbols; no generated module imports are required in probes, though adding explicit imports remains possible if future compiler behavior requires them.
   - Never rewrite the original source in place.

### 5.2 Why generated module plus transformed copy

- **VERIFIED:** A separate generated module compiles and is visible to root code and can see root-loaded declarations. This avoids injecting large dispatcher bodies into the user file and preserves original line numbers.
- **VERIFIED:** Appending the module import at the end preserves line mapping in the transformed root. Replacing route call arguments on the same line preserves original line numbers; source-map columns can be tracked for rewritten spans.
- **VERIFIED:** Handler body errors remain reported in the original handler file because handler bodies are not copied. Dispatcher/call errors point to generated module lines, which need mapping.
- **PROPOSED:** If a generated module is kept in the same directory as the root during build, relative imports in the transformed root stay valid and generated module name resolution works. Cleanup removes both temporary files after the Goose command exits.

### 5.3 Generated API dependency

- **VERIFIED (prior feasibility study):** Current Feather `src/` does not expose `feather::create`, `feather::Request`, `feather::Response`, or `res.send`. Generated code probes supplied temporary namespace facade definitions to test compilation.
- **PROPOSED:** Codegen milestone must be paired with or scheduled after the minimal public facade milestone:
  - `namespace feather;`
  - `feather::create<H, M>() -> Router<H, M>`
  - `feather::Request` / `feather::Response` with `send`, `status`, `header`, `content_type`, and request accessors.
- **PROPOSED:** If codegen is pursued before the facade is available, generated code can only target raw `HttpRequest&`/`HttpResponse&` handler signatures; it would not compile the target `res.send(...)` source.

## 6. Input and Generated Output Examples

### 6.1 Input

Illustrative target source (`app.goose`):

```goose
import feather;

fn HomeHandler(req, res) {
    res.send("Hello, World!");
}

fn CreateUserHandler(req, res) {
    res.status(201);
    res.send("created");
}

fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.post("/users", CreateUserHandler);
    app.listen(3000);
}
```

### 6.2 Generated module

Illustrative output matching the verified probe structure (`__feather_generated.goose`):

```goose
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
    var req = feather::Request { params: params, raw: request };
    var res = feather::Response { raw: copy(response) };
    if handler == Handlers.Handler0 {
        HomeHandler(req, res);
    } else if handler == Handlers.Handler1 {
        CreateUserHandler(req, res);
    } else {
        return HandlerResult.Error;
    }
    response = copy(res.raw);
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

### 6.3 Transformed root

Illustrative transformed root, line-preserving apart from appended import:

```goose
import feather;

fn HomeHandler(req, res) {
    res.send("Hello, World!");
}

fn CreateUserHandler(req, res) {
    res.status(201);
    res.send("created");
}

fn main() {
    let app = feather::create<__feather_generated::Handlers, __feather_generated::Middlewares>();
    app.get("/", __feather_generated::Handlers.Handler0);
    app.post("/users", __feather_generated::Handlers.Handler1);
    app.listen(
        3000,
        __feather_generated::dispatch,
        __feather_generated::middleware
    );
}

import __feather_generated;
```

- **PROPOSED:** The generated transformation above is the intended output shape; the enum/dispatcher/router integration was verified with a hand-produced probe containing GET/POST-like handlers, middleware, facade wrappers, `dispatch_request`, `goose run`, and `goose build`. The exact automatic rewrite of `app.get`/`app.listen` and generated names is not implemented.
- **VERIFIED simplification:** Handler calls may be direct (`HomeHandler(req, res)`); no `invoke` helper is needed.
- **PROPOSED:** If `feather::create` is not generic in the approved facade, the generator can emit `new_router<__feather_generated::Handlers, __feather_generated::Middlewares>()` or another framework-provided constructor on the same line; this avoids requiring type inference from `create()`.

### 6.4 Middleware example

For source:

```goose
app.use(LoggerMiddleware);
```

generated module adds a concrete middleware enum variant and:

```goose
if tag == Middlewares.Logger {
    return LoggerMiddleware(phase, request, response);
}
```

- **VERIFIED:** Generated middleware dispatch calling a named middleware with `(phase, HttpRequest&, HttpResponse&)` compiled and ran with the existing middleware dispatch signature.
- **PROPOSED:** Public middleware handler signature may instead take facade request/response values; this must be defined in the API facade milestone before implementation. The generator structure remains the same.

## 7. CLI Workflow Comparison

| Workflow | Feasibility | Developer experience | Compiler changes | Assessment |
| --- | --- | --- | --- | --- |
| **Option A:** `feather build` / `feather run` | **CONDITIONAL GO.** Wrapper generates temp root/module, invokes Goose, forwards flags, maps diagnostics, cleans. | Best: developer writes target source and never manages generated files. | None to Goose; requires Feather CLI wrapper/orchestrator. | **Recommended primary workflow.** |
| **Option B:** `feather generate`, then `goose build generated_main.goose` | **GO** (with same generator restrictions). Generator writes files; developer/CI invokes Goose. | More manual: generated path visible; generated artifacts need gitignore/cleanup. | None. | Recommended fallback/debug/CI mode and first implementation target. |
| **Option C:** `goose build app.goose` unchanged | **NO-GO without Goose compiler changes.** No pre-build hook, no source macro; `.build` has no generation key. | Best if it worked, but impossible today. | Requires Goose compiler modification. | Reject for this milestone. |

- **DOCUMENTED / VERIFIED:** Option C cannot be enabled through `.build`: unknown keys are rejected, and `--include` only affects C. The compiler does not run external tools during parsing/typechecking.
- **VERIFIED:** A wrapper can pass `-o` to place the executable at the intended path; `goose build --dry-run` and exit statuses are available. CLI wrapper parsing and cleanup are **PROPOSED** and untested as an implemented tool.
- **DOCUMENTED:** Goose stdlib lacks process spawning; Option A's launcher must be implemented outside pure Goose or with native FFI. Option B can be driven by `goose run generator.goose -- ...` if the generator is written in Goose, because Goose has file I/O and arguments; developer then runs `goose build` manually. This is **PROPOSED** packaging, not implemented.
- **PROPOSED:** A `feather check` command could run generation then `goose check` on the temporary root for editor/CI use; not required for initial target.

## 8. Generated File Management

### 8.1 Directory and naming

- **VERIFIED:** Generated module must live where the transformed root can import it. Same directory as the original root is the simplest location because relative imports in the root remain valid.
- **VERIFIED:** A generated root in the same directory can have a hidden distinct basename (`.feather_generated_app.goose`) and compile/run; relative imports like `import facade;` still resolve in that directory.
- **VERIFIED:** A copied sidecar must match the generated root basename (`__gen_app.build` beside `__gen_app.goose`); it built successfully.
- **PROPOSED:** Option A temporary names should include a unique build token/PID to avoid concurrent-build collisions:
  - `.<stem>.__feather_<token>.goose` (transformed root)
  - `__feather_<token>_generated.goose` (generated module)
  - `.<stem>.__feather_<token>.build` (copied sidecar when present)
  Remove all three in a `finally`/signal cleanup path. Forward `-o` explicitly so output names are stable.
- **PROPOSED:** If temporary files cannot be written beside source (read-only source tree, repository policies), fall back to a workspace under `.feather/generated/` with rewritten import paths or a mirrored source tree. This is more complex and not needed for first version if write errors are reported clearly. An isolated mirror/import rewrite is **UNKNOWN** as a verified path-resolution scheme.
- **PROPOSED:** Option B persistent output default `.feather/generated/` (gitignored) or beside source hidden generated names; `--out` can select directory. `feather generate` should never overwrite original source.

### 8.2 Git strategy

- **PROPOSED:** Generated root/module files are build artifacts and should not be committed. Add `.feather/` or `.feather_generated_*` to `.gitignore` for persistent mode; temporary mode leaves nothing to ignore after success. If a user wants reproducible offline build, generator version + source + Goose version are the source of truth.
- **PROPOSED:** Generated files should include a deterministic header comment naming generator version and source root, while line mapping remains based on generated spans; original source files remain untouched.

### 8.3 Incremental generation and caching

- **PROPOSED:** The generated module's content depends on route/use/listen call sites and generated option values, not handler bodies. Generation can cache by content hash of the root file plus generator version; any handler change still triggers Goose compilation because the root or imported module changed. Goose build caching of generated C is outside generator control (DOCUMENTED: program C builds go under `GOOSE_HOME` with per-root hashes).
- **UNKNOWN:** Whether a future persistent cache would meaningfully improve build time; generation work is likely small relative to Goose typing/C compile. Do not build a cache subsystem until measured.

### 8.4 Source maps, diagnostics, and debugging

- **VERIFIED:** `goose check --diagnostics json` outputs objects with `file`, `line`, `col`, `endLine`, `endCol`, `message`, `related`, and `text`. In a probe, an error in generated code reported the generated file/line and a related call site in the root; an error in an original handler body reported the original handler file/line.
- **PROPOSED:** Generator maintains a mapping table from generated module spans to original route/use/listen spans and from transformed root spans to original spans. For compiler errors:
  - Generated module errors: rewrite `file`/`line`/`col` to original source call or argument location.
  - Transformed root errors: map rewritten line/columns back to original line/columns.
  - Handler/module errors already pointing to untouched source files: pass through.
- **VERIFIED:** Root line count can be preserved by in-place line edits and appending the generated import at the end; generated module line mapping is explicit.
- **DOCUMENTED:** Goose has no native `#line` source-map directive for Goose source; debugger/debug-info behavior is tied to generated C and source locations. **UNKNOWN:** Debugger UX for temporary root paths; `--keep-generated` and printing generated paths/diagnostic mapping can mitigate this. Handler bodies remain in original files and are less affected.

### 8.5 Error reporting from generator

- **PROPOSED:** Generator errors should report original file, line, column, and a specific code:
  - unsupported route expression (dynamic path/handler, conditional registration, app alias)
  - unsupported listener/use form
  - duplicate/unresolvable handler if pre-checked
  - output write/cleanup failure
- **PROPOSED:** Compiler errors from generated code should never leak temporary paths when mapped; retain original diagnostic text but annotate generated location mapping. Exit status must propagate Goose's nonzero status.

## 9. Alternative Approaches

| Approach | Feasibility | Complexity | Maintainability | Compatibility | Build performance | Developer experience |
| --- | --- | --- | --- | --- | --- | --- |
| **1. External generator + CLI wrapper** | **CONDITIONAL GO** (verified output shape; wrapper not implemented) | Medium: lexer/transformer, generated module, CLI orchestration, source map | Medium: parser limited to small subset; generated module deterministic; tied to Goose v2026.6 syntax | No Goose compiler change; needs CLI/launcher and facade | One extra source pass + normal Goose build | Best target syntax; hidden generated files in Option A |
| **2. Source preprocessor modifying file in place** | **GO technically**, but poor fit | Medium-high because it must parse/rewrite and risks editing user source | Low: in-place edits dirty working tree, conflict with format/git | No compiler change | Similar to generator | Bad: generated artifacts in source, hard rollback/diagnostics |
| **3. Goose compiler modification** | **Not available under constraints** | High: changes parser/codegen/AST, language feature, release process | High maintenance; fork/pin compiler; all tooling impacted | Breaks compatibility unless upstreamed | Could be optimal | Could make exact `goose build app.goose` viable, but outside task scope |
| **4. Manual enum/dispatcher facade** | **VERIFIED baseline** | Low framework code | High; explicit user boilerplate | Fully compatible current Goose/Feather | Lowest tooling overhead | Fails requirement to avoid enum/dispatcher; acceptable fallback |
| **5. IDE/LSP-on-save or editor macro** | **UNKNOWN / not reliable** | Medium per editor | Poor: editor-dependent, not build-enforced | No compiler change | Depends on editor | Not deterministic CI; reject as primary |
| **6. C FFI/code generation bridge** | **NO-GO for handlers** | High | Unsafe/unavailable | Prior probes show C cannot call Goose handlers/exports in required direction | Not applicable | Would violate Goose handler execution and C boundary rules |
| **7. Runtime single generic callback / routing inside one handler** | **VERIFIED feasibility as manual style** | Low | High; user still writes route dispatch logic and loses generated `app.get` target | No tooling | Fast | Does not hide dispatcher/enum requirement, only moves boilerplate; fallback |

- **VERIFIED:** Existing manual enum/dispatcher + facade integration works (probe and previous study).
- **DOCUMENTED / VERIFIED:** Goose compiler modification is outside permitted Feather repository scope and would require compiler source/release decisions; not part of this study.
- **PROPOSED:** External generator is the only path satisfying hidden enums/dispatchers while keeping Goose compiler unchanged.

## 10. Risks and Limitations

- **API facade dependency (VERIFIED gap):** Current Feather does not expose `feather::create` or `res.send`; codegen cannot compile the target source without the API facade milestone. Generated dispatcher probes used temporary facade definitions.
- **Syntax subset (PROPOSED limitation):** Initial generator must reject dynamic paths, conditional/loop registration, multiple app instances, aliases, local/nested handlers, and ambiguous/generic handler cases. Broader support needs richer analysis.
- **Handler/middleware validation (VERIFIED compiler behavior, PROPOSED UX):** Goose compile errors from generated dispatcher calls can identify bad signatures, but they point at generated code until mapped. Early human-friendly validation would duplicate the typechecker and risks drift.
- **Route conflict semantics (DOCUMENTED / VERIFIED existing router):** Full route pattern validation and duplicate-shape detection live in Feather's runtime router. Generator should not reproduce them; duplicate registrations retain runtime behavior (possibly returning `RouterError` that target source ignores).
- **Parser divergence (PROPOSED risk):** A restricted scanner can mis-handle syntactically valid Goose constructs (unicode? string escapes, comments, weird formatting, generics). Must fail closed on unsupported patterns and rely on Goose for generated output validation.
- **CLI orchestration gap (DOCUMENTED):** Goose stdlib has no process execution; a wrapper/launcher is required for Option A. Cross-platform launcher packaging and distribution are unresolved; C launcher should be a deliberate tooling decision because Feather's runtime C is transport-only.
- **Temporary source location (VERIFIED mechanics, PROPOSED cleanup):** Writing beside source requires write permission and unique names for concurrent builds; crashes can leave temp files unless cleaned. Workspace/import-rewrite fallback is more complex.
- **Root sidecar handling (VERIFIED copy, PROPOSED automation):** Root `.build` must be copied/renamed for generated root basename; sidecar output names and relative C source paths need wrapper tests. Multiple generated roots concurrently could race on output/sidecar names.
- **Diagnostics/debugger mapping (PARTIAL VERIFIED):** JSON diagnostics mapping is feasible; Goose has no native Goose source-map directive; debugger stepping may show generated root temp path. Generated module errors need explicit mapping tables.
- **No privacy (DOCUMENTED):** Generated enum/dispatcher names remain visible in the Goose program; namespaces/prefixes reduce collisions but do not hide implementation from compile-time users.
- **Version coupling (DOCUMENTED):** Generated source depends on Goose v2026.6/Future Feather facade syntax and dispatcher signatures. Changes in Feather handler/middleware signatures require regenerating templates and updating mapping tests.
- **Performance (UNKNOWN):** Generator overhead likely small for literal routes, but no large-route benchmark was run; Goose still compiles the whole program after generation. Incremental generation/caching needs measurement before complexity.
- **Middleware signature (PROPOSED):** Target API does not define named middleware function signature. Generated dispatcher probe used raw `MiddlewarePhase`/`HttpRequest`/`HttpResponse`; facade middleware design is unresolved.
- **Automatic `app.listen` rewrite (PROPOSED):** Target `app.listen(3000)` must gain generated dispatcher arguments during transformation; if user code uses a custom listen wrapper or stores the return, transformation must either support or reject it. Not implemented.
- **No multi-root compilation (VERIFIED):** Cannot compile generated module separately and link; it must be imported from the single root.

## 11. Recommended Architecture

**Recommended: Option A external Feather generator + CLI wrapper, implemented after the minimal facade API, with Option B retained as a debugging/CI mode.**

Concrete architecture:

1. **Keep developer source unchanged.** Require the target shape: `feather::create()`, literal route registrations with named/qualified handlers, optional `app.use(NamedMiddleware)`, `app.listen(port)`.
2. **Generate a temporary transformed root and one namespaced generated module** in the source directory to preserve relative imports and root sidecar semantics.
3. **Generated module** contains deterministic internal enums and handler/middleware dispatchers using the verified `Router`/`dispatch_request` contract. It calls handlers directly with `feather::Request`/`feather::Response` facades and copies response state back safely.
4. **Transform root line-preservingly**:
   - `feather::create()` -> generic create with generated enum types, or direct `new_router` if facade constructor differs.
   - route handler arguments -> generated enum variants.
   - `app.listen(port)` -> `app.listen(port, generated_dispatch, generated_middleware)` (or `listen_config` equivalent).
   - append `import __feather_generated;` at end.
5. **Restrict v1 grammar** to direct registrations in `main` with literal paths and identifier handlers, plus named `app.use`; reject everything else with clear diagnostics.
6. **Wrapper CLI behavior**:
   - `feather build [goose options] app.goose` and `feather run [goose options] app.goose [-- program args]` generate, invoke Goose with forwarded flags, map diagnostics JSON/text, propagate exit code, and clean temp files.
   - `feather generate app.goose` writes persistent generated files for inspection/CI, with gitignore guidance.
   - Do not implement `goose build` hook; Option C explicitly out of scope until Goose adds build/language support.
7. **Dependency order:** implement Request/Response/create facade first (or in an explicit coordinated milestone); then generator core + Option B; then Option A wrapper, diagnostics mapping, sidecar/concurrency cleanup, middleware; test against real Feather.

**Target API verdict:** Under this architecture, the exact target snippet remains authored by the developer with no enum or dispatcher code. `app.get("/", HomeHandler)` and `app.listen(3000)` are transformed only in a temporary build copy. It works via `feather build`/`feather run` (or `feather generate` + Goose build), **not** via unchanged `goose build app.goose` directly.

## 12. Implementation Roadmap

These are proposed only; none is authorized by this study.

### Phase 0 — Contract approval and prerequisites

- Approve external generator + wrapper architecture and reject compiler modification.
- Approve supported v1 syntax subset and failure modes.
- Complete or schedule the minimal public facade (`namespace feather`, `create`, `Request`, `Response`, methods) and define named middleware signature and handler error semantics.
- Decide launcher packaging for Windows-first CLI (`feather` wrapper vs native launcher) given Goose stdlib lacks subprocess support.

### Phase 1 — Generator core and generated module

- Build isolated generator tests for lexing/mapping only the restricted syntax.
- Emit deterministic generated module with handler/middleware enums and dispatchers using verified Feather contracts.
- Implement Option B (`feather generate`) and compile/run generated output.
- Add failure diagnostics for unsupported constructs and generated-code error mapping table.

### Phase 2 — Wrapper CLI and build integration

- Implement `feather build`/`feather run`/`feather check` orchestration invoking Goose without compiler modification.
- Forward flags (`--cc`, `-o`, `--debug`, `--diagnostics`, `--offline`, etc.), propagate exit codes.
- Copy/rename sidecar, clean temp root/module/sidecar on success/failure, unique names for concurrent builds.
- Map JSON diagnostics to original source locations; verify handler body errors and generated dispatcher errors.

### Phase 3 — Coverage and hardening

- Add named middleware dispatcher support and no-op middleware path.
- Test handlers from root, imported modules, namespaced modules, packages; multiple HTTP methods; multiple routes; wrong signatures; duplicate route behavior; route params/query facade access.
- Test relative imports, multiple modules, sidecars, read-only source failure, concurrent builds, `feather run` arguments.
- Establish deterministic snapshots and Goose version lock (Goose v2026.6).

### Phase 4 — Optional scope decisions

- Decide whether to support `listen_config`, multiple app instances, custom handlers/overloads, faster parser integration, persistent generated workspace, or IDE mapping.
- Measure generator overhead and consider incremental caching only if evidence warrants.

## 13. Final Decision

**CONDITIONAL GO.**

- **YES**, Feather can hide handler enums, middleware enums, dispatcher functions, handler IDs, generic router parameters, and internal dispatch arguments through automatic build-time code generation **without modifying the Goose compiler**, provided development uses a Feather wrapper command (`feather build` / `feather run`) or a two-step `feather generate` + `goose build` workflow.
- **YES**, generated Goose source can compile, build, and run against existing Feather `Router` and dispatch APIs; a hand-produced generated module proved handler dispatch, middleware dispatch, facade wrapping, module/package handler visibility, hidden generated root placement, and sidecar copying.
- **CONDITIONAL YES**, the exact API:
  ```goose
  let app = feather::create();
  app.get("/", HomeHandler);
  app.listen(3000);
  ```
  can be authored without enums/dispatchers and compiled through the Feather wrapper. It requires:
  1. The Feather public facade (`feather::create`, `Request`, `Response`, `send`, etc.) to exist; codegen alone does not provide `res.send`.
  2. A launcher/wrapper to invoke generation and Goose build/run because Goose has no pre-build hook and its stdlib has no subprocess API.
  3. A restricted initial source subset: direct literal route registrations in `main`, visible top-level/module/package handlers, optional named middleware, no dynamic/conditional registration.
  4. Generated-file management (temporary hidden root/module beside source, sidecar copy, cleanup, source-map diagnostics).
  5. Acceptance that `app.get` returns/ignores router errors and full duplicate/route validation remains a runtime router concern.
- **NO-GO** for the target source under an unchanged `goose build app.goose` command with no generator wrapper and no Goose compiler modification: Goose does not run external generators during build, and `.build` has no source-generation hook.
- **NO-GO** for codegen alone as a substitute for the API facade; the target handler body syntax still needs the facade milestone.

Do not implement the generator from this study. Proceed only after explicit milestone approval and the facade/dependency decisions above.
