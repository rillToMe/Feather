# Feather Developer Experience (DX) Design

Milestone 17 audited the public API and improved the developer experience without changing the HTTP runtime architecture, the Goose compiler, or the native transport. Verified environment:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
PowerShell 7.6.6
Windows Winsock2 loopback
Feather CLI 0.17.0
```

## 1. API audit findings

| Area | Finding | Decision |
| --- | --- | --- |
| Application creation | `feather::create<H, M>()` requires explicit generic types for manual enum dispatchers. Generated apps use `let app = feather::create();` and the generator supplies the types. | Keep raw API; generator transformation remains the intended ergonomic path. |
| Configuration startup | `app.listen_config(config, error)` is the public configuration entry point, but the generator rejected it, forcing configured apps to hand-write enum dispatchers. | Generator now accepts `app.listen_config(config, error);` and appends generated dispatcher arguments. |
| Route registration | `Router` already exposes `get`, `head`, `post`, `put`, `patch`, `delete`, `options`, and `use`. Generated apps had no generation-time validation for invalid paths, duplicate route shapes, or unsupported route methods. | Generator validates literal route patterns, equivalent duplicate shapes, and rejects `connect`/`trace` calls with source-located diagnostics. |
| Handler signatures | Generated handlers use `fn Name(req: feather::Request&, res: feather::Response&)`. Named middleware keeps the raw `(phase, request, response)` signature. | Keep signatures; document middleware facade as deferred. |
| Request accessors | `req.method()`, `path()`, `param()`, `query()`, `header()`, `has_header()`, and `body()` are consistent and preserve borrowing. `QueryParams` is about 128 KiB and must stay caller-owned. | No new request accessor was added. A constructor returning `QueryParams` by value could copy a large struct and obscure scratch ownership. |
| Response helpers | `res.status()`, `header()`, `content_type()`, and `send()` already validate before mutation and return typed errors. No safe generic `res.json(obj)` existed. | Add `res.json(raw_json)` for a validated pre-serialized JSON value with no partial mutation on failure. |
| HTTP status handling | `res.status(code)` already accepts `100..599` and leaves status unchanged outside the range. Unknown status reason phrases remain `Unknown`. | Reuse existing behavior; no new status table. |
| Header management | `res.header()` and `res.content_type()` reuse `set_header` validation and case-insensitive replacement. Failed validation leaves headers unchanged. | Keep existing helpers; no duplicate header API. |
| Query and path parameters | Path parameters are decoded and borrowed from `RouteParams`; query parsing uses caller-owned scratch and returns `QueryResult`. Malformed query escapes return `MalformedEncoding`. | Keep scratch semantics; document example usage with explicit scratch initialization. |
| Error handling | `RouterError`, `ServerConfigError`, `HttpHeaderError`, `ResponseBodyError`, and `ResponseStatusError` exist, but config errors had no human-readable descriptions for examples/logs, and assigning an over-long bind address directly can hit limited-array capacity. | Add `set_server_bind_address`, `server_config_error_message`, and `server_error_message`. Keep generator diagnostics source-located. |
| Generator diagnostics | Existing diagnostics include original path, line, column, and a `Reason:` line. Invalid path/duplicate route problems previously appeared only at runtime (and could be silently ignored by generated calls). | Add located generation-time diagnostics with the offending pattern/value and suggested correction. Do not remap Goose compiler diagnostics. |
| CLI execution | Exit codes and cleanup behavior were already hardened in Milestone 16. | Unchanged behavior; version reports `0.17.0` with the updated generator. |

## 2. Final public API examples

### Generated application

```goose
import feather from "../src";
import os;
import std;

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Hello from simple_server!");
}

fn main() {
    let app = feather::create();
    app.get("/", HomeHandler);
    app.get("/hello/:name", GreetHandler);
    app.post("/echo", EchoHandler);
    app.listen(requested_port as i32);
}
```

`feather check examples/simple_server.goose` and `feather build examples/simple_server.goose` apply the generator automatically. Direct `goose build` still does not run the generator.

### Response JSON helper

```goose
fn JsonHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.json("{\"service\":\"request_response\"}");
}
```

`feather::json(response, value) -> ResponseJsonError` accepts a single pre-serialized JSON value up to `MAX_HTTP_BODY_LEN` (8192 bytes):

```goose
enum ResponseJsonError { Ok, TooLarge, InvalidJson }
```

On success it replaces `Content-Type` with `application/json` and replaces the body. On `TooLarge` or `InvalidJson` it leaves status, headers, and body unchanged. Validation uses the Goose standard library `json` reader (`json::reader`, `json::skip`, `json::finish`), so a value is checked for complete JSON syntax before any mutation.

### Server configuration

```goose
var config = default_server_config();
let bind_error = set_server_bind_address(config, "127.0.0.1");
if bind_error != ServerConfigError.Ok {
    print("Invalid bind address: ", server_config_error_message(bind_error), "\n");
    return;
}
config.port = 3000;
config.request_timeout_ms = 5000;
config.max_request_len = 512;
config.max_response_len = 1024;

let app = feather::create();
app.get("/", HomeHandler);
app.use(LoggerMiddleware);

var error: i64 = 0;
app.listen_config(config, error);
if error != 0 {
    print("Server failed: ", error, " - ", server_error_message(error), "\n");
}
```

Existing direct field assignments such as `config.bind_address = "0.0.0.0";` remain valid because Goose v2026.6 accepts string-literal assignment to a fixed limited byte array. `set_server_bind_address` is the checked alternative that validates and copies the address, avoiding a limited-array capacity abort on over-long input.

Configuration helpers added in `src/server.goose`:

```goose
fn set_server_bind_address(config: ServerConfig&, address: const u8[:]) -> ServerConfigError
fn server_config_error_message(error: ServerConfigError) -> const u8[:]
fn server_error_message(code: i64) -> const u8[:]
```

Existing `default_server_config`, `validate_server_config`, `listen_config`, and legacy `listen(port, ...)` remain compatible. Default values and validation rules are unchanged.

### Routing methods

Generated applications support all existing route registration methods:

```goose
app.get("/", HomeHandler);
app.head("/health", HealthHandler);
app.post("/users", CreateUserHandler);
app.put("/users/:id", UpdateUserHandler);
app.patch("/users/:id", PatchUserHandler);
app.delete("/users/:id", DeleteUserHandler);
app.options("/users", OptionsHandler);
```

Generator behavior:

- Route paths must be one string literal, start with `/`, contain only printable ASCII bytes (33..126), and not contain `?`.
- Static and `:param` segments follow router validation: parameter names are 1-32 ASCII letters/digits/`_`, unique per pattern, at most 8 per route; consecutive empty segments are rejected; root `/` and one trailing slash are accepted.
- Duplicate registration is rejected at generation time when method and equivalent pattern shape match. Parameter names do not distinguish shapes (`/users/:id` and `/users/:name` collide for the same method). Different methods on the same shape are allowed.
- `app.connect` and `app.trace` are rejected with an unsupported-method diagnostic; the raw `Router` still returns `RouterError.UnsupportedMethod` for them.
- `app.listen_config` requires exactly two arguments (`config`, `error`) before generated dispatcher arguments are inserted.

Duplicate route behavior for generated sources changed from a runtime-only `RouterError` (which generated statements could ignore silently) to a generation-time diagnostic with the original location and previous registration. Existing raw router behavior is unchanged.

## 3. Classification

| Proposed or existing API | Classification | Notes |
| --- | --- | --- |
| `feather::create<H, M>()`, `new_router` | Verified with Goose v2026.6 | Manual enum dispatch path remains supported. |
| Generated `let app = feather::create();`, named route handlers, named middleware | Requires generator transformation | Root calls are rewritten to generated enum variants and dispatcher arguments. |
| `app.get/post/put/patch/delete/head/options`, `app.use` | Verified with Goose v2026.6 | Existing router methods; generated calls validated before transformation. |
| `app.listen(port)` | Verified with Goose v2026.6 + generator transformation | Generator inserts dispatcher arguments. |
| `app.listen_config(config, error)` | Requires generator transformation | Generator inserts dispatcher arguments; runtime signature unchanged. |
| `req.method/path/param/query/header/has_header/body` | Verified with Goose v2026.6 | Existing facade, borrowed results, caller-owned query scratch. |
| `res.status/header/content_type/send` | Verified with Goose v2026.6 | Existing checked mutations with no partial mutation on failure. |
| `res.json(raw_json)` / `ResponseJsonError` | Verified with Goose v2026.6 (Goose stdlib `json` reader) | Accepts pre-serialized JSON text only; validates before mutation. |
| `set_server_bind_address`, `server_config_error_message`, `server_error_message` | Verified with Goose v2026.6 | New additive helpers in `src/server.goose`. |
| Generic `res.json(object)` via Goose reflection over arbitrary structs | Not currently feasible | Goose v2026.6 field reflection is limited; fixed byte buffers such as `u8[..32]` fail with `fields requires a concrete struct or variant type`. No fake generic serializer was added. |
| Arbitrary TOML/YAML-style config builder or extra `ServerConfig` fields | Not implemented | Only fields with working runtime enforcement exist. |
| Route groups, wildcards, catch-all, regex, optional segments, dynamic registration | Not currently feasible / not authorized | Router remains a restricted static/parameter pattern matcher. |
| Typed middleware facade | Not implemented | Middleware retains the raw `(phase, request, response)` signature; facade deferred. |
| Automatic Goose diagnostic remapping | Not implemented | Generator reports original source positions for its own diagnostics; Goose compiler diagnostics are forwarded honestly, not fabricated. |
| Runtime function values for handlers/middleware | Not currently feasible | Goose function values are compile-time only; enum tags plus generated dispatchers remain required. |

## 4. JSON capability inspection

Goose v2026.6 ships a standard library `json` module. It provides a writer (`json::format_string`, `json::format_key`, `json::format_bool`, `json::format_int`, `json::format_number`) that appends to a byte builder, a document parser (`json::parse`), and a streaming reader (`json::Reader`, `json::skip`, `json::finish`). The reader validates complete JSON values without reflection or generic struct serialization.

Goose generic reflection is not a general object serializer: previous verified probes compiled generic serialization only for scalar fields, `const u8[:]` fields, and nested structs, and failed for fixed-byte fields such as `u8[..16]` (`fields requires a concrete struct or variant type, got u8[..16]`) with no generic enum, array, optional, or map support. A `res.json<T>(value: T)` would therefore be incomplete and easy to misuse.

Minimal safe alternative implemented:

- `res.json(value)` takes already serialized JSON bytes, checks the 8192-byte body limit, validates one JSON value with the stdlib reader, then sets `Content-Type: application/json` and replaces the body atomically.
- Callers build JSON explicitly with byte buffers, `format(...)`, and/or the stdlib `json` writer (`json::format_string`, `json::format_key`, etc.), then pass the bytes to `res.json`.
- Invalid JSON returns `ResponseJsonError.InvalidJson`; oversized input returns `ResponseJsonError.TooLarge`; both leave the existing response unchanged. This avoids silently emitting malformed `application/json`.
- A future generic object serializer requires verified reflection/const-for support for fixed byte arrays and all model types; it is not claimed now.

## 5. Request API review

Existing accessors were kept unchanged because they already satisfy the ownership and consistency requirements:

- `method()` returns an `HttpMethod` copy.
- `path()` returns a borrowed slice of the raw target before `?`.
- `param(name)` returns a decoded route parameter borrowed from `RouteParams`.
- `query(name, scratch)` parses into caller-owned `QueryParams` and returns borrowed `QueryResult.value`; malformed or over-limit queries clear scratch and return no value.
- `header(name)`/`has_header(name)` perform ASCII case-insensitive lookup and distinguish missing from empty-valued headers.
- `body()` returns a borrowed slice of fixed request-body storage.

`QueryParams` contains 32 pairs of fixed 2048-byte buffers (about 128 KiB), so a convenience constructor returning it by value was rejected: it could hide a large copy. Handlers keep initializing `var scratch: QueryParams = QueryParams { items: [] };` explicitly. No hidden allocations or references to temporary storage were introduced.

## 6. Error handling review

- Request parsing remains typed through `ParseResult`/`ParseError`; no silent acceptance changes.
- Response mutation errors remain typed and leave response state unchanged on failure; `res.json` follows the same rule.
- Route registration remains typed (`RouterError`) at runtime; the generator now adds source-located generation-time checks for literal invalid paths, duplicate equivalent shapes, unsupported methods, and wrong `listen_config` arity.
- Configuration errors remain typed through `ServerConfigError`; new message helpers provide actionable text without changing validation results or numeric `SERVER_ERROR_*` codes.
- Generator diagnostics keep `path:line:column: message` plus `Reason:` and name the offending pattern/method/previous registration where available.
- CLI execution keeps distinct exit codes (`2` usage, `1` CLI/generator/system failure, Goose compiler exit code, application exit code) and does not remap Goose compiler positions.
- No source position is fabricated for generated code. Generated dispatcher errors still point at generated files with `// source:` comments.

## 7. Examples

- `examples/simple_server.goose`: minimal generated application with GET `/`, GET `/hello/:name`, and POST `/echo`.
- `examples/request_response.goose`: generated application demonstrating request accessors, query scratch, headers, binary echo, and `res.json`.
- `examples/server_config.goose`: generated application demonstrating `ServerConfig`, `set_server_bind_address`, validation messages, configured request limit, and `app.listen_config(config, error)`.
- `examples/rest_api.goose`: improved generator-style REST CRUD example using named handlers and middleware, facade request/response helpers, `res.json`, and `app.listen_config(config, error)`. It no longer uses hand-written enum dispatchers.
- Existing raw/manual examples such as `examples/facade_server.goose` and `examples/routed_server.goose` remain supported unchanged.

Each example is checked with `feather check` and built with `feather build`. `tests/rest_api_curl_integration.ps1` and `tests/dx_examples_curl_integration.ps1` run the server examples on loopback ports `18082`, `18088`, `18089`, and `18090`.

## 8. Deferred items and compatibility

- No Goose compiler changes, C transport changes, concurrency, keep-alive, TLS, HTTP/2, package manager, watcher, scaffolding, or new HTTP protocol features.
- Generic object JSON serialization is deferred because Goose reflection is incomplete for Feather's model types.
- Typed middleware facade, route groups, wildcards, and automatic Goose diagnostic remapping remain deferred.
- Raw APIs (`HttpRequest`/`HttpResponse`, validators, serializers, router, middleware, raw server helper functions, `listen`) keep their signatures and behavior. Generated applications without invalid/duplicate routes remain compatible; duplicate/invalid generated source now fails earlier with a clear diagnostic instead of being silently ignored at runtime.
