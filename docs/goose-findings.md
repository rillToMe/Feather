# Goose Language Findings

Investigated against the installed compiler:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
```

Evidence came from the installed documentation (`docs/reference.md`, `docs/goose_spec.md`, `docs/packages.md`, `docs/command_line.md`), standard library sources, existing samples, and isolated probe programs compiled and run with `goose run` / `goose check`.

## Verified language features

### Structs, enums, and functions

- Structs and fixed-mode enums work as documented. Enum variants compare with `==` / `!=`.
- Functions are free functions. UFCS (`value.function(...)`) works, but there are no methods or `impl` blocks.
- `assert(condition)` aborts on failure; `print(...)` renders values; `format(out, ...)` and `str(...)` build text/byte arrays.
- `format(out, value)` appends the decimal text of an integer to a growing limited byte array (verified with `var temp: u8[..32] = []; format(temp, 12345);`).
- Generic functions can use `out.cap`, `out.len`, `out.append(...)`, and `out.resize(...)`. `.cap` is only available on limited arrays, so a generic function that uses `out.cap` instantiates for `u8[..k]` and `u8[..]` but not for grow-only `u8[>..]`.
- Function overloading by parameter count and parameter types works, including multiple generic `serialize_response` overloads with `HttpMethod` and `HttpVersion` parameters.
- A function may return a C-like enum (for example `HttpHeaderError`); callers compare results with `==`/`!=`. A non-void function call used as an expression statement may discard its result (`f(1);` compiled and ran), so existing statement-style callers of `add_header`/`set_header` continue to compile after those helpers began returning `HttpHeaderError`.
- A function can return a struct with a fixed-size prefix and a resizable final field; `make_get_request() -> HttpRequest` worked.
- `const T&` parameters can read structs containing resizable fields without copying. Whole-value assignment through a reference works for such structs (`request = copy(parsed)`), which lets the parser build a local `HttpRequest` and publish it only on success.
- `const u8[:]` slices support indexing (`input[i]`), range slicing (`input[a..b]`), and open-ended slicing (`input[a..]`). Slices taken from an input slice work as `const u8[:]` arguments and can be appended into limited byte arrays.
- A read-only reference to a sequential resizable array (`const HttpHeader[>..]&`) works for validation helpers that iterate headers without copying or mutating them.
- C-like enums with many variants compile and compare with `==` / `!=`; structs containing only scalars and C-like enums return by value and copy implicitly.
- `i64` maximum literal `9223372036854775807` is accepted and usable in arithmetic overflow guards.
- `while` loops support `continue`, `&&` short-circuit conditions, and early `return`.
- `for i in NAME` works where `NAME` is a top-level integer constant.
- Top-level `let NAME = value;` constants can be used as compile-time array capacities (`u8[..MAX_HTTP_BODY_LEN]`).

### Array family

- `T[k]`: fixed length, fixed size.
- `T[]`: variable size, fixed length after construction. It is frozen: fields or locals of this type cannot be reassigned, and `.clear()` is not available on `u8[]`.
- `T[..k]`: limited array with compile-time capacity `k`, inline and fixed-size. It supports `push`, `append`, `clear`, `pop`, `len`, `cap`, `resize`, and whole assignment if the new length fits capacity. Exceeding capacity aborts at runtime with `limited array capacity exceeded`.
- `T[..]`: limited array with runtime-chosen capacity (`var buf: u8[..] = [..64];`); variable-size class because its capacity metadata is constructed at runtime. `.cap` returns the chosen capacity; `push`, `append`, `clear`, `resize`, and `len` work.
- `T[>..]`: grow-only resizable array. It supports `push`, `append`, `pop`, `pop_n`, `resize`, and `clear` where the compiler proves no live reference/slice into it would be invalidated. `.cap` is not available on `T[>..]` (error: `.cap is not available on u8[>..]`); `append` grows the array instead of rejecting at a fixed ceiling.
- `T[>..<]`: grow-shrink resizable array; references into it may live only in variables, not in stored fields or elements.
- Arrays of variable-size elements are sequential: they can be iterated and appended, but cannot be indexed or `pop`ped. `HttpHeader[>..]` is sequential because `HttpHeader` contains `u8[]` fields.
- `.remove()` is not an array member. Header removal uses a temporary array plus explicit `copy(...)`.
- Array equality compares length then elements, including between different array kinds/slices with the same element type.

### Copying and ownership

- Fixed-size values copy implicitly.
- Non-fixed values (`T[]`, `T[..]`, `T[>..]`, structs containing them) never copy implicitly at value-typed destinations. An explicit `copy(x)` is required.
- `copy(x)` accepts a value or reference, not a slice. `copy(slice)` is rejected with `copy takes a value or a reference, not a slice`.
- A read-only slice parameter (`const u8[:]`) accepts string literals, `u8[]`, `u8[..k]`, and `u8[>..]` without copying at the call boundary.
- Copying a slice into an owned `u8[]` works with `str(slice)`, which constructs the bytes directly at the destination. Probe verified exact byte preservation, including bytes `0` and `255`.
- Whole assignment of a resizable array, or a struct whose tail is resizable, is clear-then-construct. The right-hand side may not reference the assigned array. Computing new contents in a separate variable and assigning `copy(...)` works.
- A struct with a fixed-size prefix and a resizable final field can be copied with `copy(...)`. A resizable struct with a variable-size prefix fails at codegen with `copying this resizable value is unsupported (variable-size prefix)`.

### References, slices, and lifetimes

- `T&` is a non-null reference; `T?` is a nullable reference. `.=` binds/rebinds references; `.==` compares reference identity.
- `T[:]` is a slice/view with a static lifetime root. No lifetime annotations are written.
- Returning a slice from a function is allowed when its root is caller-visible. A slice read from a container is rooted at the container variable.
- The compiler rejects shrinking an array while a live slice rooted at it exists. Verified error:
  `cannot call remove_header, which shrinks hs while v is still used: it may hold a reference or slice into it`.
- References into grow-only arrays remain valid across `push`; verified a header-value slice stayed valid after adding another header.

### Struct layout restrictions

- In an ordinary struct, a resizable field (`T[>..]`, `T[>..<]`) must be the final field. A second resizable field is rejected:
  `resizable field ... must be the final field; use root struct for independently stored fields`.
- An ordinary struct cannot hold a resizable field after variable-size fields for practical use:
  - Passing the resizable field to a function expecting `T[>..]&` is rejected:
    `cannot reference a resizable value nested in a variable-size prefix or an ADT payload; reference the owning variable instead`.
  - Copying such a struct is rejected at codegen:
    `copying this resizable value is unsupported (variable-size prefix)`.
  - Direct member operations such as `r.headers.push(...)` can compile, but the layout still blocks the public header API that takes `HttpHeader[>..]&` and blocks copying the response/request.
- `root struct` allows multiple independently stored resizable fields in any order, but root owners cannot be returned or passed by value, cannot be copied, and cannot live inside another struct or array. That rules out `new_response(status) -> HttpResponse` with a root response.
- Fixed-size limited arrays (`u8[..k]`) provide inline struct-owned buffers that keep the struct's prefix fixed-size, allowing a resizable tail after them.
- Growing a limited array with `resize(n, fill)` requires the fill value; `resize(n)` without a fill value fails at runtime with `resize growth requires a fill value`.
- A limited array can be resized to capacity with `resize(MAX, 0)`, sliced mutably as `buffer[start..MAX]`, and passed as a mutable `u8[:]` slice to C, which writes directly into the caller's storage. The array length is unchanged by the C call; the Goose layer tracks received byte counts.

## Routing and middleware capability audit (Milestone 5)

Probes compiled and ran with the installed Goose v2026.6 compiler using CLANG64.

### Function values and callbacks

- Function values are compile-time generic parameters. `fn apply<F>(x: i64) -> i64 { return F(x); }` works when called as `apply(1, inc)` with a named function or `apply(3) { it + 4 }` with a trailing block. Named block parameters (`{ x => ... }`) and multiple block parameters (`{ a, b => ... }`) work.
- Writing a function value as an ordinary parameter (`fn apply<F>(x: i64, f: F)`) fails with `function value types are compile-time only and cannot be stored`. Function values cannot be stored in variables, struct fields, arrays, or returned:
  - `let f = inc;` fails with `function values are compile-time only and cannot be stored (§7.6)`.
  - `struct S { f: fn(i64) -> i64 }`, `var fs: fn(i64) -> i64[2]`, and `fn make() -> fn(i64) -> i64` fail with `function value types are compile-time only and cannot be stored`.
  - There are no runtime function pointers or closures-as-objects.
- Blocks and nested functions capture enclosing locals. A block can read and write an enclosing `var`; a nested `fn` can read and write enclosing locals and can be passed as a static function value. A nested function may also capture a generic function-value parameter and a reference parameter; a nested `respond` function captured the router and handler/middleware dispatchers and was passed to a generic server helper.
- Function values do not escape. Returning a nested function value is rejected by the compiler. Returning the result of calling a nested function (`return get();`) works.
- Recursive higher-order functions work when marked `recursive fn`: `recursive fn walk<F>(n: i64) -> i64 { ... walk(n - 1, F) }` compiled and ran. Nested recursive functions also work.

### Chaining and multiple function values

- One generic function can receive one function value per unbound generic parameter by passing function values after the regular arguments: `fn run<A, B, H>(...)` called as `run(ctx, mw1, mw2, handler)` works when each value is forwarded to a distinct generic parameter.
- Passing multiple function values to a single generic parameter fails with `N function value(s) for K unbound generic parameter(s)` or `no matching overload`. A call like `run(3, mw, h)` where `run<G>` forwards to `mw` and `h` fails; the same applies to `A(x, B, H)` inside a generic function.
- Chaining two middleware functions works with a nested adapter function:
  `fn tail(c: Ctx&) -> i64 { return B(c, H); }` followed by `A(ctx, tail)`. The verified chain executed before/after code in order (`mw1` before, `mw2` before, handler, `mw2` after, `mw1` after).
- A middleware written as `fn mw<Next>(ctx: Ctx&) -> i64 { ... let r = Next(ctx); ... }` can call `Next` and run code before and after it. Early return without calling `Next` works. This is compile-time HOF chaining, not a runtime `next()` function.

### Router data and dispatch design

- Generic structs work: `struct Route<H>`, `struct Router<H, M>`, and `struct RouteMatch<H>` compiled and ran. A generic struct with a resizable final field can be returned by value (`new_router<H, M>()`), passed by `const Router<H, M>&`, iterated, and copied with `copy(...)`.
- Generic parameters that cannot be inferred from arguments require explicit type arguments: `new_router<Action, Mw>()` works; `new_router()` fails with `cannot infer all generic parameters (use explicit <...>)`.
- `default<H>()` works for a C-like enum and was used to build a no-match `RouteMatch<H>`.
- A resizable field must be the final field of an ordinary struct. `Router<H, M>` therefore stores `middleware: M[..MAX_MIDDLEWARE]` before `routes: Route<H>[>..]`. Putting `routes` first fails with `resizable field routes of struct Router must be the final field; use root struct for independently stored fields`.
- UFCS works for router methods (`app.get(...)`, `app.use(...)`, `app.listen(...)`) and method names `get`, `post`, `put`, `patch`, `delete`, `head`, `options`, `use`, and `listen` compile as ordinary functions.
- Enum tags can be stored in arrays and structs and dispatched with `match` or `if` chains. This is the supported replacement for stored callbacks: `Route<H>` stores a handler tag and `Router<H, M>` stores middleware tags.
- Handlers can access application state in two verified ways:
  - The dispatcher or handler is a nested function that captures enclosing locals and mutates them (`state.hits += 1`).
  - State or a context struct is passed by reference through the dispatcher signature.
  Stored handler tags carry no closure environment, so the dispatcher is responsible for passing request, params, response, and any state it captures or receives.

### References and lifetimes

- Returning a slice rooted in a `for` loop variable fails: `returning a reference rooted in p, which dies with this function`. Returning a slice rooted in a container via indexed access (`return params.items[i].value;`) or `for &p in ...` works.
- `RouteParams` with fixed limited arrays copies implicitly. `Route` patterns are stored as owned `u8[]` via `str(pattern)`, so registration does not retain references into caller buffers.
- `get_route_param` returns a `const u8[:]` rooted in the `RouteParams` container; it is valid while that container is alive and must be copied if retained beyond dispatch.

## Native C FFI and build

- `extern fn name(args) -> T = "c_symbol";` binds a Goose declaration to a C symbol. The older `extern "symbol" fn ...` form is deprecated. `goose check` typechecks extern declarations without compiling or linking the C.
- What can cross matches `docs/goose_spec.md` §7.10 and `docs/reference.md` §24: integer/float scalars, `bool`, flat fixed-size structs/arrays/fixed enums, `T&` as a pointer, `T[:]` as `{ data, len }`, and `T[>..]&` as a builder. `bool` is `uint8_t` on the C side.
- A `u8[:]` slice crosses as a C struct matching `typedef struct { uint8_t *data; int64_t len; } sl_u8;` generated by Goose. A separately compiled `c_sources` file does not see generated typedefs, so it can define a matching slice struct (used in `src/tcp_transport.h`). The ABI match was verified by C writing through a mutable `u8[:]` and returning bytes to Goose.
- Mutable slice parameters (`u8[:]`) accept a caller's `u8[..k]` or sub-slice and let C write into that storage. Read-only parameters use `const u8[:]`; both have the same C slice layout.
- `T&` out parameters cross as pointers and work for `i64&`, `i32&`, and `u64&` outputs. Example verified: `tcp_listen(port, out_handle, out_port, out_error)` fills handles, ports, and error codes through pointers.
- `u64` works for opaque nonzero handles. The C side maps Winsock `SOCKET` values to nonzero `uint64_t` tokens; no pointer or internal allocation is exposed.
- A package's native C goes in a sidecar beside its entry file. For Feather's package root that is `src/feather.build` with `c_sources = ["tcp_transport.c"];` and `c_libs_windows = ["ws2_32"];`. `goose run` builds that C into a shared library and loads it (printing `building the package feather's C` on first build); `goose build` compiles and links it into the executable.
- C source in `c_sources` is compiled separately from the generated Goose C. Include `<winsock2.h>` and link `ws2_32` on Windows. A standalone C test can compile the backend source directly with the CLANG64 compiler and `-lws2_32`.
- `goose run --cc <path>` and `goose build --cc <path>` select the C compiler. On this machine the default PATH compiler is MSYS2 `ucrt64` `clang-cl`; passing `--cc E:\Tools\msys2\clang64\bin\clang.exe` (or setting `GOOSE_CC`) keeps the native transport on CLANG64. Both `goose run` (shared library) and `goose build` (executable) were verified with CLANG64.
- Goose `bool` extern returns are `uint8_t` (`0`/`1`), and C functions returning `uint8_t` work with Goose `bool`. C functions with `int64_t`/`uint64_t`/`int32_t` parameters and pointer out parameters matched the generated prototypes.
- `extern fn` can bind symbols with explicit names (`= "feather_tcp_init"`) so C symbols can be prefixed without changing Goose call names.
- The package sidecar applies to any program importing the package, so even HTTP-only tests/examples now build the native C when run with `goose run` or `goose build`; `goose check` remains C-free.

## Unsupported or unavailable APIs

- `.clear()` on `u8[]` (error: `.clear is not available on u8[]`).
- `.remove()` on arrays.
- `copy()` of a slice (`u8[:]`).
- Indexing or `pop` on sequential arrays (arrays of variable-size elements).
- Returning, passing, or nesting a `root struct` by value.
- Multiple resizable fields in an ordinary struct.
- Referencing a resizable field nested after a variable-size field through a reference parameter.
- Storing function values in variables, struct fields, or arrays, returning them, or declaring `fn(...)` fields/types.
- Passing more than one function value to a single generic function parameter; use one generic parameter per function value or an enum-tag dispatcher.
- Returning a slice rooted in a loop variable; return a slice rooted in a container instead.
- Generic parameter inference from a return type or empty argument list; pass explicit type arguments such as `new_router<Action, Mw>()`.

## Public API, namespace, and configuration probes (Milestone 6)

Probes compiled and run against the installed Goose v2026.6 compiler:

- `import feather from "../src";` loads the package entry and transitive imports. Declarations from files without a `namespace` are visible unqualified.
- A package with `namespace helper_ns;` keeps `helper_ns::value()` qualified. Importing the package entry makes that qualified name reachable from the root, but unqualified `value()` fails with `unknown function: value`.
- `namespace h = helper_ns;` inside the package entry is file-local: the root using `h::value()` fails with `unknown function: h::value`.
- Goose has no privacy, export list, or re-export syntax. Namespaces change qualification and type identity only; they cannot hide internal declarations from importers.
- Function-value generic parameters can be forwarded through wrapper generic functions to nested dispatch/server helpers while preserving the tag-dispatcher architecture.
- Runtime limited arrays compile and run: `var buf: u8[..] = [..cap];` with a runtime `i64` capacity supports `.cap`, `.resize`, slicing, and mutable slices passed to `tcp_recv`. Feather uses this for configurable request and response buffer ceilings.
- `ServerConfig` validation and IPv4 parsing run in Goose; only the numeric host-order IPv4 value crosses FFI to C for `bind`.

## Compiler version and verification commands

```text
goose version
goose check <file.goose>
goose run <file.goose> --cc <clang64-path>
goose build <file.goose> --cc <clang64-path>
```

All `src/`, `examples/`, and `tests/` Goose files were checked with `goose check`, and examples/tests were run with `goose run` using the CLANG64 compiler. The C transport test was compiled and run with CLANG64. Router and middleware probes were compiled and run in an isolated temporary directory; the resulting tests are in `tests/router_test.goose`.

## Public API redesign feasibility probes

Probes compiled and run with Goose v2026.6 against the actual package:

- A generic function can accept a function value after its regular arguments (`app.get("/", HomeHandler)` where `get<F>(app: App&, path)` ignores `F`); the function value still cannot be stored in data or focused back through a generic struct type.
- `struct Holder<F>` with `Holder<Home>` compiles when only non-function fields are used, but passing `Holder<Home>` to `fn run<F>(h: const Holder<F>&)` is rejected: `cannot pass Holder<inc> as const Holder<F>&`.
- Chained generic registration returning function-value-parameterized struct types fails inference on the second call: `cannot pass AppNode<F, Empty> as A`.
- `const for <F> in [inc, dec]` is rejected because function values are not valid `const for` list constants.
- `type` is a keyword: `fn type(...)` and `res.type(...)` fail with `expected identifier in function declaration/field access, found 'type'`.
- UFCS calls resolve field names before methods: `request.method()` and `response.status(201)` fail with `field ... is not callable`.
- A package without `namespace mylib;` is not reachable as `mylib::...` or `mylib.value`; namespace-qualified types/functions work with `namespace mylib;`, and qualified generic calls like `mylib::create<H, M>()` compile.
- A global value named after the package (`let mylib = Token {}`) makes `mylib.create()` compile via UFCS, but does not provide `mylib.Type` syntax and is not an idiomatic namespace replacement.
- A `Request` facade holding `const HttpRequest&` and `const RouteParams&` compiled and ran. A `Response` facade holding `HttpResponse&` failed when header mutation could shrink the response: `cannot call invoke: it shrinks raw_response while res is still used, and res may refer into raw_response`. Holding `HttpResponse` by value compiled and ran.
- Generic methods using `const for`/`const if` serialized nested structs with `i64`, `bool`, and `const u8[:]` fields as JSON. A fixed-size field `u8[..16]` failed with `fields requires a concrete struct or variant type, got u8[..16]`.
- A query helper returning a fixed `QueryValue` copy built from a local `QueryParams` compiled and ran; returning a borrowed parsed query value is not safe because `QueryParams` storage is caller-owned.
- No public facade implementation was added; details and ranking are in `docs/api-redesign-feasibility.md`.

## Developer experience probes (Milestone 17)

Probes compiled and run with Goose v2026.6 against the actual package:

- The Goose standard library `json` module is importable as `import json;`. `json::reader(text)`, `json::skip(reader)`, and `json::finish(reader)` validate one complete JSON value without reflection; malformed JSON leaves `finish` false. `res.json(value)` uses this path before mutating response state.
- Assigning a string literal to a fixed limited byte-array field compiles and works for valid lengths: `config.bind_address = "0.0.0.0";` compiled and produced the expected bytes. This does not protect against over-capacity input, so `set_server_bind_address` validates with `parse_ipv4_address` before clearing/appending.
- `print(...)` renders an enum value as its qualified type and variant name (for example `ServerConfigError.InvalidPort`). Message helpers still provide lowercase actionable text for logs/examples.
- Function results may be discarded as statements in Goose: generated calls such as `app.listen_config(config, error, dispatch, middleware);` and facade mutation calls can ignore their returned enum/bool without a compile error.
- Generator route validation can use decoded string literal values (`Get-GooseStringValue`) and check bytes/chars before transformation; source tokens retain original line/column for diagnostics. Duplicate shapes were verified equivalent across parameter-name changes (`/users/:id` vs `/users/:name`).
