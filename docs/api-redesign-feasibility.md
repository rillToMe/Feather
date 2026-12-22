# Feather Public API Redesign Feasibility Study

Status: research and feasibility study only. This document does not implement the public API redesign, change production `src/`, modify `PRD.md`, or begin the transition away from the current low-level API. All syntax below was checked with the installed Goose compiler; target syntax that Goose rejects is listed explicitly.

Tested toolchain and platform:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
Windows 11 (build 26300), Winsock2
```

Probes were compiler-checked and, where applicable, built and run in an isolated temporary directory using the actual `src/` package. Probe artifacts were removed.

## 1. Executive Summary

The API specification's direction is mostly compatible with Goose, but its main target application cannot be expressed with Goose v2026.6 as written. The blockers are language constraints, not framework bugs:

1. **Named handlers and middleware cannot be stored in an application object.** Function values are compile-time entities. `app.get("/", HomeHandler)` can be made to compile by declaring `get` with an unbound function-value generic parameter, but the handler value cannot be stored in a runtime `App`, route array, variable, or field. It therefore cannot be dispatched later by `app.listen(3000)`.
2. **`app.listen(3000)` cannot locate an arbitrary handler dispatcher.** Current routing stores enum tags and requires the dispatcher function values to be supplied at the `listen`/`dispatch` call because they cannot be looked up from data. A facade must still receive a dispatcher at `create`/`listen` time, or a separate code generator must synthesize one.
3. **The draft namespace syntax is not Goose syntax.** `feather.create()` and `feather.ServerConfig` fail because `import feather from "..."` does not create a value namespace `feather`. Goose uses `feather::create()` and `feather::ServerConfig` when the facade file declares `namespace feather;`.
4. **`res.type(...)` is not a legal identifier.** `type` is a Goose keyword. A facade method must use another name, such as `content_type` or `set_type`.
5. **Respond/Request facades are feasible.** A `Request` holder with borrowed references and a by-value `Response` wrapper compiled and ran with the real Feather types. Named handler functions with untyped parameters compiled as generic function values and worked through an enum-tag dispatcher.
6. **Automatic JSON is only partially feasible.** Goose's `const for`/`const if` reflection can serialize simple scalar, slice, and nested-struct fields. Fixed-size byte arrays like `u8[..16]`, enums, and arrays are not generically handled.

Recommendation: keep the current enum-tag plus dispatcher architecture for the first facade milestone, adopt `Request`/`Response` facades and a namespaced facade, and revise acceptance criteria 1, 3, and 5. Do not imitate runtime callbacks with unsafe workarounds. True named-handler registration requires a new Goose capability or an explicit external code-generation tool decision.

## 2. Verified Goose Constraints

### 2.1 Function values and registration

| Probe | Result |
| --- | --- |
| `app.get("/", HomeHandler)` where `get<F>(app: App&, path)` accepts an extra function value | Compiled when `F` was unused. Calling `app.get` mutated `let app` fields successfully. This proves call syntax, not storage. |
| Storing `F`: `let f = F;` | Rejected: `function values are compile-time only and cannot be stored (§7.6)`. |
| Generic struct parameterized by a function value: `struct Holder<F> { n: i64 }`, `Holder<Home>` | Compiled and ran when only `.n` was accessed. |
| Passing `Holder<inc>` to `fn run<F>(h: const Holder<F>&)` to call `F` | Rejected: `argument 1: cannot pass Holder<inc> as const Holder<F>&`. Function-value type arguments do not unify back into function-value generic parameters. |
| Builder chain: `create().get("/", Home).get("/about", About)` where `get` returns `AppNode<F, A>` | Rejected on the second registration: `cannot pass AppNode<F, Empty> as A`. Inference does not propagate a function-value-containing generic type through the next call. |
| `const for <F> in [inc, dec]` | Rejected: `const for source requires a scalar or string constant, or supported integer constant expression`. Function values are not iterable compile-time constants. |
| Storing function values in fields, arrays, or returning them | Already verified unsupported in `docs/goose-findings.md`. |

Optional middleware has the same limitation: `app.use(LoggerMiddleware)` can bind a function-value parameter, but the middleware cannot be retained for later dispatch. A middleware dispatcher must also be supplied, unless a future code generator or compiler feature supplies it.

### 2.2 Namespace and naming

| Probe | Result |
| --- | --- |
| `import mylib from "./globalpkg"; mylib.create()` where package files have no `namespace` | Rejected: `unknown identifier: mylib`. |
| `mylib::Config` when package files have no `namespace mylib;` | Rejected: `unknown type: mylib::Config`. |
| Package with `namespace mylib;`, root using `mylib::create()` and `mylib::Config { ... }` | Compiled and ran. |
| Namespaced package with `mylib.create()` | Rejected: `unknown identifier: mylib`. |
| Package exposing a global `let mylib = Token {}`; root calling `mylib.create()` | Compiled and ran via UFCS on the global value. This cannot express type syntax like `mylib.ServerConfig`, is non-idiomatic, and is not recommended. |
| Qualified generic call `mylib::create<H, M>()` | Compiled and ran. |
| `feather.create()` against current `src/` | Current `src/feather.goose` has no namespace and no `feather` value; the dot call fails. |
| `fn type(...)` or `res.type(...)` | Rejected: `expected identifier in function declaration, found 'type'` and `expected identifier in field access, found 'type'`. |
| UFCS method name colliding with a struct field (`request.method()`, `response.status(201)`) | Rejected: `field method is not callable`, `field status is not callable`. |

A side finding: because Feather modules have no privacy, user code defining `ascii_lower` collided with Feather's internal `ascii_lower` and produced `ambiguous call to ascii_lower`. Namespacing facade types and UFCS methods under `namespace feather;` lets method lookup find the facade namespace first and avoids global name pollution for method calls.

### 2.3 Generic inference

`create<H, M>()` cannot be inferred from a variable declaration or later use:

```text
var app: Router<H, M> = create();
error: no matching overload for call to create
  candidate create ... cannot infer all generic parameters (use explicit <...>)
```

The same applies to `new_router()` with no explicit type arguments. A non-generic `App` could avoid explicit generics, but it cannot store arbitrary user enums. Enum-to-integer casts are also unavailable (`as requires a numeric source, got H`), so a non-generic facade cannot accept user enum tags as integers without a separate ID mapping.

## 3. Handler Registration Options

### A. Explicit enum tags plus dispatcher (currently viable)

Keep the existing architecture:

- Routes store a user handler enum tag.
- The application passes a concrete dispatcher function value at dispatch/listen time.
- Middleware uses the same pattern.
- Named handler functions can have the simplified facade signature; the dispatcher maps tags to handler calls.

This preserves type safety and existing router semantics. It does not meet acceptance criterion 3, and `app.listen(3000)` must change to accept the dispatcher(s), or a facade must require them earlier.

### B. Compile-time builder / higher-order chain (not viable)

Probes showed that function values can appear in generic type arguments in narrow cases, but a value carrying a handler cannot be returned and then accepted by a generic parameter to recover that handler. Chained registration with multiple distinct handlers also fails generic inference on the second route. A builder API would need a language feature Goose does not provide.

### C. External source generation (separate product decision)

A pre-build tool could scan route declarations and generate a hidden enum plus dispatcher, allowing the target application spelling after transformation. This introduces generated source, build integration, diagnostics, and a tool outside the Goose-native framework. It is not part of this study and should not be assumed. If strict target syntax is mandatory, this is the only currently conceivable route without changing Goose; it requires explicit approval and a separate architecture/test plan.

### D. Future Goose language/runtime support (not available)

Storable function values, closures as data, compiler-generated dispatch, or macros could remove the blocker. None exists in Goose v2026.6. Do not predict or depend on it.

## 4. Facade Feasibility

A tested facade shape using the real package types:

```goose
import feather from "../src";

enum Handlers { Home, About }
enum Middlewares { None }

struct Request {
    params: const RouteParams&,
    raw: const HttpRequest&
}

struct Response {
    raw: HttpResponse
}

fn method(req: const Request&) -> HttpMethod { return req.raw.method; }
fn send(res: Response&, value: const u8[:]) -> bool { ... }
fn invoke<F>(req: const Request&, res: Response&) { F(req, res); }

fn HomeHandler(req, res) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Hello, World!");
}
```

Verified facts:

- `Request` can hold borrowed `const HttpRequest&` and `const RouteParams&`. Borrowed reads of `target`, `headers`, `body`, and route params are safe during handler execution.
- `Response` must hold `HttpResponse` by value. Holding `HttpResponse&` was rejected when response header mutation could shrink the header array:

  ```text
  error: cannot call invoke: it shrinks raw_response while res is still used,
  and res may refer into raw_response
  ```

  The by-value facade compiles; the framework can copy the response into the facade before the handler and publish it back only after the handler succeeds. This also lets a handler failure discard partial response mutations. The cost is copying the response body buffer and headers per dispatch and once on publish; a later internal redesign could let the facade own the response through serialization instead.
- Handler functions may omit parameter types (`fn HomeHandler(req, res)`) and still work: untyped parameters make the handler a generic function value instantiated with `const Request&`/`Response&` at the call. Public documentation should still show explicit facade types for clarity and for users who write non-generic helper functions.
- Facade types are needed for the target method names. Adding UFCS functions directly to `HttpRequest`/`HttpResponse` fails for `method()` and `status()` because those names are fields.
- An integrated probe registered two routes with the existing `Router<Handlers, Middlewares>`, called `dispatch_request`, and produced `true 200 Welcome to Feather Framework!` with the facade handler signature.
- Method names must avoid Goose keywords and internal helper collisions. Putting facade declarations in `namespace feather;` makes `feather::send(res, ...)` resolve through `res.send(...)` for `feather::Response`, independent of unrelated global functions.

## 5. Request API Design

| Proposed API | Feasible return | Ownership and constraints |
| --- | --- | --- |
| `req.method()` | `HttpMethod` | Returns `req.raw.method`. No allocation. |
| `req.path()` | `const u8[:]` | Slice of raw `target` before `?`; valid while request is alive. |
| `req.header(name)` | borrowed `const u8[:]` plus presence information | Case-insensitive scan of raw headers. Existing `get_header` returns `""` for missing and empty values alike; the facade must define missing-value handling (for example a small holder with `found: bool` and a borrowed value) rather than silently conflating them. |
| `req.param(name)` | `const u8[:]` | Borrowed from `RouteParams`; existing missing value is empty. Route params are decoded by the existing router. |
| `req.body()` | `const u8[:]` | Borrowed from raw request body; binary-safe; valid during handler. |
| `req.query(name)` | design choice | Existing `parse_query` writes decoded values into a caller-owned `QueryParams` local, so it cannot return a borrowed slice safely. A probe returning a fixed `QueryValue { found, has_value, value: u8[..MAX_HTTP_TARGET_LEN] }` compiled and ran, but uses roughly 128 KiB of parse scratch and copies up to 2 KiB per lookup. A single-key decoder or caller scratch design would avoid that cost. Missing parameter, valueless key, and empty value must remain distinguishable. |

Request facade methods should be `const Request&` readers. `QueryParams` state should not be embedded in every `Request` if it makes every handler pay ~128 KiB stack cost for handlers that never read queries.

## 6. Response API Design

Response methods are mutating builder operations; they are not value-returning immutable builders. In Goose, UFCS mutates the first argument, matching the target statement style.

Proposed semantics:

- `res.status(code)` sets status only through a validated range decision (status validation policy still needs definition; the current serializer does not reject every arbitrary status).
- `res.header(name, value)` returns `HttpHeaderError` and never mutates on invalid names/values. Callers may ignore the result in simple code, but the facade must not silently turn an invalid header into a response; returning the error or recording a response failure state is needed.
- `res.content_type(value)` replaces `res.type(value)` because `type` is a keyword. It sets `Content-Type` through the same validated header helper.
- `res.send(body)` must check `body.len <= MAX_HTTP_BODY_LEN` before writing. Limited-array overflow aborts, and current `set_body` does not perform a checked capacity failure. `send` should return `bool`/an error or record failure without mutating partial body bytes. Existing serializers already handle HEAD, bodyless statuses, Content-Length, and zero-byte failure behavior.
- Header/body serialization remains the existing checked serializer; the facade must not bypass its validation guarantees.

### JSON feasibility

A constrained generic serializer using `recursive fn`, `const if same<T, ...>`, and `const for <N, A> in fields<T>` compiled and ran:

```text
{"user":{"id":7,"active":true},"ok":true}
```

It also serialized `const u8[:]` string fields:

```text
{"id":7,"name":"ada"}
```

Limits verified:

- `u8[..16]` fields failed because the generic field instantiation enters the fallback struct branch:

  ```text
  error: fields requires a concrete struct or variant type, got u8[..16]
  ```

  There is no generic “is fixed byte array” or array-length reflection query in v2026.6, so fixed-size strings cannot be handled generically without a type-specific serializer or changing model fields to slices.
- Enums, arrays, optionals, and maps are not handled by this reflection pattern without additional explicit design.
- Serialization to a growing temporary must still enforce the response body ceiling before publishing; a dedicated checked writer or pre-check is needed.
- A generic `res.json(value)` should therefore be documented as supporting a specific subset, rejected at compile time for unsupported field types via `const assert`, or replaced initially by explicit JSON text plus helper functions. It should not be advertised as automatic JSON serialization of arbitrary Goose values.

## 7. Server API and Namespace

### Namespace

Recommended facade form:

```goose
import feather from "../src";

fn main() {
    let app = feather::create<Handlers, Middlewares>();
    app.get("/", Handlers.Home);
    app.get("/about", Handlers.About);
    app.listen(3000, handle, middleware);
}
```

This requires the package entry or a facade module to declare `namespace feather;` and place public facade declarations there. Existing internal declarations remain global in the current package, so no privacy increase is implied; `docs/public-api.md` already documents that limitation. Namespacing the facade is still useful for UFCS resolution and for keeping public method names out of user global overload sets.

If the product wants unqualified `create<...>()` instead, that is simpler but retains the current global-name collision risk. The literal `feather.create()` spelling should not be pursued via a fake global token.

### Creation and configuration

- `create()` without type arguments cannot return a handler-parameterized app in Goose v2026.6. Two honest options:
  1. `feather::create<Handlers, Middlewares>()`, preserving enum type safety.
  2. A non-generic app with string/integer handler keys, which loses type safety and still requires a dispatcher mapping keys to functions.
- Recommended interim option is 1. It hides `new_router` construction, buffer types, and dispatch mechanics while retaining compile-time tag typing.
- `feather::ServerConfig` can be a new facade config type mapping `host` to the existing validated `bind_address`, retaining IPv4 parsing and all timeout/size validation. It must not bypass `validate_server_config`.
- `app.listen(3000)` cannot hide the handler dispatcher in the enum-tag model. It must accept dispatcher function values, or a framework helper must be called with them. Error reporting is also currently incomplete at the facade level: existing `listen(port)` discards its internal error code. A facade should return a typed error or expose a documented error result rather than silently discarding startup/runtime failures.

## 8. Acceptance Criteria Status

| Criterion | Status with Goose v2026.6 |
| --- | --- |
| 1. Named handlers registered independently | Blocked for direct `app.get(path, Handler)` storage. Named handler functions themselves compile and work behind a dispatcher. |
| 2. Multiple distinct handlers in one app | Feasible with enum tags and dispatcher; integrated probe passed. |
| 3. Users never write a handler dispatcher | Blocked without Goose language support or external code generation. |
| 4. Middleware optional | Feasible at API level with a framework no-op middleware dispatcher, but middleware functions still cannot be registered by name without a dispatcher/ID mechanism. |
| 5. Default server minimal config | Defaults exist; `listen` still needs compile-time dispatcher selection, so the zero-argument-dispatch spelling is blocked. |
| 6. Existing router behavior correct | Preserved; no router change needed. |
| 7. Parser and serializer guarantees intact | Preserved if facade delegates to existing parser/serializer and checked body/shape limits. |
| 8. Request/response ownership safe | Feasible with borrowed Request fields and by-value Response facade; query and response copy costs need explicit design. |
| 9. Public API syntax compiles | Only after correcting namespace syntax, `type` keyword usage, explicit generic creation, and handler registration/listen spelling. |
| 10. No unverified language features assumed | Verified by probes; blocked items documented above. |
| 11. Internal implementation replaceable | Partially improved by facade/types, but Goose has no privacy; internals remain visible and users can still depend on them. |

## 9. Recommended Next Steps

1. Decide whether strict acceptance criteria 1, 3, and 5 are mandatory now. If yes, approve a separate code-generation or Goose-language-feature track; it is not implementable in the framework today.
2. Otherwise approve an interim facade milestone limited to:
   - `namespace feather;` public facade.
   - `Request` and `Response` wrapper types with tested UFCS methods.
   - `feather::create<Handlers, Middlewares>()` and config/listen wrappers that still accept dispatchers.
   - Typed error handling for header/body/startup failures.
   - Query lookup design decision before implementation.
3. Keep the sequential server and all existing low-level declarations unchanged; add tests for facade ownership, body/serialization limits, borrowed request data, response validation, and router/tag behavior.
4. Choose JSON scope separately: constrained reflective serializer with compile-time rejection, or explicit JSON text helpers.
5. Do not start production implementation solely from the illustrative snippets in the design specification.

## 10. Remaining Risks and Unresolved Questions

- Handler/middleware dispatch still requires user code or external code generation; no facade-only change can eliminate that under Goose v2026.6.
- `Response` by-value copy adds per-request memory/copy cost; an internal architecture that owns facade responses through serialization would avoid it but touches current dispatch boundaries.
- Query convenience API has no zero-copy safe return under current `QueryParams` storage; choose cost/API tradeoff explicitly.
- Missing versus empty values for headers and query parameters need defined return types.
- JSON reflection cannot generically inspect fixed byte arrays, enums, arrays, or optionals.
- Namespace facade does not create privacy; helper collisions remain possible for global functions.
- `ServerConfig` error reporting and listen return/error semantics are not yet specified.
- No production integration, HTTP server behavior test of the facade, or concurrency/worker interaction was tested in this study; those belong to an approved implementation milestone.
