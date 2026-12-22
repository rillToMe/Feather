# Feather Request and Response Facades

Milestone 13 adds an additive `feather` namespace facade over the existing HTTP and router types. The facade wraps the current `HttpRequest`, `HttpResponse`, `RouteParams`, query parser, header validation, and response serialization; it is not a second HTTP implementation.

Verified toolchain:

```text
goose v2026.6 (runtime 7dae532b125a)
clang version 23.1.8 (target x86_64-w64-windows-gnu, MSYS2 CLANG64)
```

The facade is available through the existing package entry point:

```goose
import feather from "../src";
```

## Application facade

```goose
let app: Router<Handlers, Middlewares> = feather::create<Handlers, Middlewares>();
```

`feather::create<H, M>()` returns the existing `Router<H, M>` from `new_router<H, M>()`. It does not introduce a parallel router. Explicit generic arguments are required in Goose v2026.6 because `create()` has no runtime arguments from which to infer `H` and `M`.

Existing low-level router, HTTP, server, middleware, and transport declarations remain available unchanged.

## Request facade

The framework dispatcher constructs a request facade from the raw request and matched route parameters:

```goose
var req = feather::new_request(request, params);
```

`Request` holds borrowed references to the raw `HttpRequest` and matched `RouteParams`. It must not outlive either owner. It does not copy the request body or allocate query storage.

Methods are ordinary namespace functions reached through Goose UFCS:

```goose
req.method()                 // HttpMethod
req.path()                   // const u8[:], request target without ?query
req.param("id")              // const u8[:], decoded route parameter
req.query("name", scratch)   // QueryResult, using caller-owned QueryParams
req.header("X-App")          // const u8[:], case-insensitive lookup
req.has_header("X-App")      // bool, distinguishes missing from empty
req.body()                   // const u8[:], raw request body
```

### Ownership and lifetime rules

- `method()` returns the `HttpMethod` value by copy.
- `path()` returns a borrowed slice of the raw request target before the first `?`. The raw target is unchanged.
- `param(name)` returns the existing router's decoded route-parameter slice, borrowed from `RouteParams`. Missing parameters return `""`.
- `header(name)` returns a borrowed slice from the raw header list. Lookup is ASCII case-insensitive. A missing header and an empty-valued header both return `""`; use `has_header(name)` to distinguish presence.
- `body()` returns a borrowed slice of the fixed-body storage. Empty and binary bodies are preserved; no body copy is made.
- Returned slices remain valid only while the underlying request/params/scratch owner is alive. Copy them with `str(...)` or explicit copying if retaining them beyond handler dispatch.

### Query access

`QueryParams` is ~128 KiB, so the facade does not embed it in every `Request`. Query parsing uses a caller-owned scratch value:

```goose
var scratch = QueryParams { items: [] };
let result = req.query("name", scratch);
if result.status != QueryParseStatus.Ok {
    // MalformedEncoding or TooManyParameters; scratch is cleared
}
if result.found && result.has_value {
    // result.value is borrowed from scratch
}
```

`QueryResult` contains:

```goose
struct QueryResult {
    status: QueryParseStatus,
    found: bool,
    has_value: bool,
    value: const u8[:]
}
```

- `query` calls the existing `parse_query` on each invocation and clears/reuses the supplied scratch.
- Malformed encoding returns `QueryParseStatus.MalformedEncoding`; more than 32 non-empty pairs returns `TooManyParameters`. Error results have `found = false`, `has_value = false`, `value = ""`, and cleared scratch storage.
- On success, missing keys have `found = false`; a valueless key such as `?flag` has `found = true, has_value = false`; an empty value such as `?name=` has `found = true, has_value = true` with a zero-length value.
- Repeated keys preserve existing parser semantics: all pairs remain in `scratch` in order, and `query` returns the first matching pair.
- `result.value` is borrowed from `scratch`; do not retain it across further parsing into the same scratch or beyond scratch lifetime.

## Response facade

The dispatcher constructs a response facade from the current raw response:

```goose
var res = feather::wrap_response(response);
// call handler with Request& and Response&
feather::commit_response(res, response);
```

`Response` owns an `HttpResponse` by value. `wrap_response` copies the current raw response into the facade. `commit_response` copies a local snapshot back into the raw response; it does not partially mutate the destination. The dispatcher should commit only after a successful handler call. This by-value pattern avoids Goose borrow-check rejection that can occur when a response holder keeps a mutable reference while header storage may resize.

`feather::new_response(status: i32) -> Response` constructs a facade with empty headers and body and the supplied initial status. Validated mutation uses `res.status(...)`.

### Response methods

```goose
res.status(201)                      // ResponseStatusError
res.header("X-App", "Feather")       // HttpHeaderError
res.content_type("text/plain")       // HttpHeaderError
res.send("Hello, World!")            // ResponseBodyError
res.json("{\"status\":\"ok\"}")      // ResponseJsonError
```

- `status(code)` accepts the HTTP status range `100..599` inclusive. Values outside that range return `ResponseStatusError.OutOfRange` and leave the previous status unchanged. Known and unknown reason phrases retain existing serializer behavior (`Unknown` for unmapped codes).
- `header(name, value)` delegates to existing `set_header`, so it validates names/values before mutation, rejects empty names, control bytes, and CR/LF injection with `HttpHeaderError.InvalidName`/`InvalidValue`, and replaces all case-insensitive matching headers with one header. Failed validation leaves headers unchanged.
- `content_type(value)` sets the `Content-Type` header through the same validated `set_header` path. It replaces existing `Content-Type` entries case-insensitively. `type` is not a valid Goose identifier and is not used.
- `send(body)` delegates to checked `set_body_checked`. Bodies up to `MAX_HTTP_BODY_LEN` (8192 bytes) succeed; larger bodies return `ResponseBodyError.TooLarge` and leave the previous body unchanged. Empty and arbitrary binary byte bodies are accepted and copied into response storage.
- `json(value)` accepts one pre-serialized JSON value (UTF-8 bytes of a JSON object, array, string, number, boolean, or null, with optional surrounding JSON whitespace). It first rejects values over `MAX_HTTP_BODY_LEN` with `ResponseJsonError.TooLarge`, then validates complete JSON syntax with the Goose standard library `json` reader (`json::reader`, `json::skip`, `json::finish`) and returns `ResponseJsonError.InvalidJson` on failure. Validation happens before any mutation; failures leave status, headers, and body unchanged. On success it replaces `Content-Type` with `application/json` and replaces the body, preserving all other headers and the current status.
- Failed mutations do not partially alter response state. Header validation failure does not remove prior headers; body overflow does not clear the prior body; invalid status does not change status; invalid/oversized JSON does not change headers or body.

Configured per-connection `ServerConfig.max_response_len` remains enforced by the existing checked response serializer during server send; `send` enforces the fixed body-storage capacity before mutation. Serialization behavior, HEAD/bodyless rules, and Content-Length generation are unchanged.

### Response errors

```goose
enum ResponseStatusError { Ok, OutOfRange }
enum ResponseBodyError { Ok, TooLarge }
enum ResponseJsonError { Ok, TooLarge, InvalidJson }
```

Header and Content-Type operations return the existing `HttpHeaderError`. A new general facade error enum was avoided so existing header errors stay reusable and body/status/JSON errors remain explicit.

### Dispatcher integration

The existing enum-tag dispatcher remains required. A dispatcher wraps facade objects, invokes the selected named handler, and commits the response:

```goose
fn handler(
    handler: Handler,
    request: HttpRequest&,
    params: const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    var req = feather::new_request(request, params);
    var res = feather::wrap_response(response);

    if handler == Handler.Home {
        HomeHandler(req, res);
    } else if handler == Handler.About {
        AboutHandler(req, res);
    } else {
        return HandlerResult.Error;
    }

    feather::commit_response(res, response);
    return HandlerResult.Ok;
}

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    assert(res.status(200) == feather::ResponseStatusError.Ok);
    assert(res.content_type("text/plain") == HttpHeaderError.Ok);
    assert(res.send("Hello, World!") == feather::ResponseBodyError.Ok);
}
```

The full runnable example is `examples/facade_server.goose`; its curl script is `tests/facade_curl_integration.ps1`. Middleware continues to use the existing raw signature and lifecycle; this milestone does not add a middleware facade.

## JSON support

Goose v2026.6 includes a standard library `json` module with a writer (`json::format_string`, `json::format_key`, `json::format_bool`, `json::format_int`, `json::format_number`), a document parser, and a streaming reader. `res.json(value)` uses the reader to validate a single pre-serialized JSON value before mutation, then sets `Content-Type: application/json` and the body atomically. This gives a safe minimal JSON helper without reflection or a fake generic serializer.

Callers build JSON explicitly with byte buffers, `format(...)`, and/or the stdlib writer, then pass the bytes to `res.json`:

```goose
var body: u8[..MAX_HTTP_BODY_LEN] = [];
body.append("{\"service\":\"feather-rest-api\",\"users\":\"/users\"}");
assert(res.json(body) == feather::ResponseJsonError.Ok);
```

Generic `res.json(object)` is deferred. Goose reflection is not a general serializer: verified probes compiled only scalar fields, `const u8[:]` fields, and nested structs, and failed for common fixed-byte model fields such as `u8[..32]` (`fields requires a concrete struct or variant type, got u8[..16]`). Goose has no generic reflection support for enums, general arrays, optionals, or maps in this path. Implementing a generic `json<T>` would therefore be incomplete and easy to misuse; see `docs/dx-design.md` for the capability classification.

## Not available yet

- Typed middleware facade; named middleware uses the existing raw `(phase, request, response)` signature through the source generator.
- Generic object JSON serialization via reflection; use explicit JSON bytes and `res.json` for now.
- Automatic middleware discovery without registration, worker pools, concurrency, keep-alive, or transport changes.
- Request/response facade fields are visible because Goose has no privacy/export controls. Fields (`Request.raw`, `Request.params`, `Response.raw`) are implementation details; use the facade methods and construction/commit helpers documented above.

Named handler and optional named middleware registration without hand-written enums or dispatcher functions is provided by the external build-time generator in `tools/feather-generator/`; see `docs/generator.md`. The generated program still uses this facade and the existing router/server/dispatcher architecture.
