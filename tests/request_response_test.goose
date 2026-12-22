import feather from "../src";
import std;

enum FacadeTestHandler {
    Home,
    Param,
    Query,
    Echo
}

enum FacadeTestMiddleware {
    None
}

fn make_request(method: HttpMethod, target: const u8[:]) -> HttpRequest {
    var request = HttpRequest {
        method: method,
        target: "",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };
    request.target.append(target);
    return request;
}

fn empty_params() -> RouteParams {
    return RouteParams { items: [] };
}

fn test_request_accessors() {
    var raw = make_request(HttpMethod.Post, "/users/42?name=Ada+Lovelace");
    raw.body.append("payload");
    add_header(raw.headers, "X-Test", "value");
    add_header(raw.headers, "X-Empty", "");

    var params = empty_params();
    params.items.push(RouteParam { name: "id", value: "42" });
    params.items.push(RouteParam { name: "decoded", value: "a b" });

    var req = feather::new_request(raw, params);
    assert(req.method() == HttpMethod.Post);
    assert(req.path() == "/users/42");
    assert(req.param("id") == "42");
    assert(req.param("decoded") == "a b");
    assert(req.param("missing") == "");
    assert(req.header("x-test") == "value");
    assert(req.header("X-EMPTY") == "");
    assert(req.has_header("x-empty"));
    assert(!req.has_header("missing"));
    assert(req.header("missing") == "");
    assert(req.body() == "payload");
}

fn test_request_empty_and_binary_body() {
    var raw = make_request(HttpMethod.Get, "/");
    var params = empty_params();

    var req = feather::new_request(raw, params);
    assert(req.body().len == 0);

    raw.body.push(0);
    raw.body.push(255);
    raw.body.push(65);
    raw.body.push(0);
    var binary_req = feather::new_request(raw, params);
    let body = binary_req.body();
    assert(body.len == 4);
    assert(body[0] == 0);
    assert(body[1] == 255);
    assert(body[2] == 65);
    assert(body[3] == 0);
}

fn test_request_query() {
    var raw = make_request(
        HttpMethod.Get,
        "/items?name=Ada+Lovelace&flag&empty=&dup=first&dup=last"
    );
    var params = empty_params();
    var req = feather::new_request(raw, params);
    var scratch = QueryParams { items: [] };

    let name = req.query("name", scratch);
    assert(name.status == QueryParseStatus.Ok);
    assert(name.found);
    assert(name.has_value);
    assert(name.value == "Ada Lovelace");

    let flag = req.query("flag", scratch);
    assert(flag.status == QueryParseStatus.Ok);
    assert(flag.found);
    assert(!flag.has_value);
    assert(flag.value.len == 0);

    let empty = req.query("empty", scratch);
    assert(empty.status == QueryParseStatus.Ok);
    assert(empty.found);
    assert(empty.has_value);
    assert(empty.value.len == 0);

    let missing = req.query("missing", scratch);
    assert(missing.status == QueryParseStatus.Ok);
    assert(!missing.found);
    assert(!missing.has_value);
    assert(missing.value.len == 0);

    let duplicate = req.query("dup", scratch);
    assert(duplicate.status == QueryParseStatus.Ok);
    assert(duplicate.found);
    assert(duplicate.value == "first");
    assert(scratch.items.len == 5);
    assert(scratch.items[3].value == "first");
    assert(scratch.items[4].value == "last");

    var bad_raw = make_request(HttpMethod.Get, "/items?bad=%GG");
    var bad_req = feather::new_request(bad_raw, params);
    let bad = bad_req.query("bad", scratch);
    assert(bad.status == QueryParseStatus.MalformedEncoding);
    assert(!bad.found);
    assert(!bad.has_value);
    assert(bad.value.len == 0);
    assert(scratch.items.len == 0);
}

fn test_request_query_too_many() {
    var target: u8[..MAX_HTTP_TARGET_LEN] = [];
    target.append("/items?");
    for i in (MAX_QUERY_PARAMS + 1) {
        if i > 0 {
            target.push(38);
        }
        target.push(107);
    }
    var raw = HttpRequest {
        method: HttpMethod.Get,
        target: "",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };
    raw.target.append(target);
    var params = empty_params();
    var req = feather::new_request(raw, params);
    var scratch = QueryParams { items: [] };
    let result = req.query("k", scratch);
    assert(result.status == QueryParseStatus.TooManyParameters);
    assert(!result.found);
    assert(scratch.items.len == 0);
}

fn test_response_mutations_and_errors() {
    var res = feather::new_response(200);
    var raw = new_response(0);
    feather::commit_response(res, raw);
    assert(raw.status == 200);
    assert(raw.headers.len == 0);
    assert(raw.body.len == 0);

    assert(res.status(201) == feather::ResponseStatusError.Ok);
    assert(res.status(99) == feather::ResponseStatusError.OutOfRange);
    assert(res.status(600) == feather::ResponseStatusError.OutOfRange);

    assert(res.header("X-App", "Feather") == HttpHeaderError.Ok);
    assert(res.header("Bad Name", "value") == HttpHeaderError.InvalidName);
    assert(res.header("X-Injected\r\n", "value") == HttpHeaderError.InvalidName);
    assert(res.header("X-App", "safe\r\nX-Injected: yes") == HttpHeaderError.InvalidValue);
    assert(res.header("x-app", "Updated") == HttpHeaderError.Ok);

    assert(res.content_type("text/plain") == HttpHeaderError.Ok);
    assert(res.content_type("application/json") == HttpHeaderError.Ok);
    assert(res.content_type("text/plain\r\nX-Injected: yes") == HttpHeaderError.InvalidValue);

    assert(res.send("Hello") == feather::ResponseBodyError.Ok);
    assert(res.header("X-New", "bad\r\nvalue") == HttpHeaderError.InvalidValue);
    assert(res.content_type("text/plain\r\nX-Injected: yes") == HttpHeaderError.InvalidValue);
    assert(res.send("replacement") == feather::ResponseBodyError.Ok);
    assert(res.status(700) == feather::ResponseStatusError.OutOfRange);

    feather::commit_response(res, raw);
    assert(raw.status == 201);
    assert(raw.headers.len == 2);
    assert(get_header(raw.headers, "x-app") == "Updated");
    assert(get_header(raw.headers, "content-type") == "application/json");
    assert(!has_header(raw.headers, "x-new"));
    assert(raw.body == "replacement");
}

fn test_response_body_boundaries() {
    var res = feather::new_response(200);
    var raw = new_response(0);
    assert(res.send("keep") == feather::ResponseBodyError.Ok);

    var large: u8[..MAX_HTTP_BODY_LEN + 1] = [];
    for i in (MAX_HTTP_BODY_LEN + 1) {
        large.push(65);
    }

    assert(res.send(large) == feather::ResponseBodyError.TooLarge);
    feather::commit_response(res, raw);
    assert(raw.body == "keep");

    assert(res.send(large[0..MAX_HTTP_BODY_LEN]) == feather::ResponseBodyError.Ok);
    feather::commit_response(res, raw);
    assert(raw.body.len == MAX_HTTP_BODY_LEN);
    assert(raw.body[0] == 65);
    assert(raw.body[MAX_HTTP_BODY_LEN - 1] == 65);
}

fn test_response_json_helper() {
    var res = feather::new_response(202);
    var raw = new_response(0);
    assert(res.header("Content-Type", "text/plain") == HttpHeaderError.Ok);
    assert(res.header("X-Keep", "yes") == HttpHeaderError.Ok);
    assert(res.send("keep") == feather::ResponseBodyError.Ok);

    assert(res.json("{\"ok\":true}") == feather::ResponseJsonError.Ok);
    feather::commit_response(res, raw);
    assert(raw.status == 202);
    assert(get_header(raw.headers, "content-type") == "application/json");
    assert(get_header(raw.headers, "x-keep") == "yes");
    assert(raw.body == "{\"ok\":true}");

    assert(res.json("[]") == feather::ResponseJsonError.Ok);
    assert(res.json("\"text\"") == feather::ResponseJsonError.Ok);
    assert(res.json("123") == feather::ResponseJsonError.Ok);
    assert(res.json("true") == feather::ResponseJsonError.Ok);
    assert(res.json("null") == feather::ResponseJsonError.Ok);
    assert(res.json("{\"a\":[1,true,null,\"x\"]}") == feather::ResponseJsonError.Ok);
    feather::commit_response(res, raw);
    assert(raw.body == "{\"a\":[1,true,null,\"x\"]}");

    assert(res.header("Content-Type", "text/plain") == HttpHeaderError.Ok);
    assert(res.send("still-keep") == feather::ResponseBodyError.Ok);
    assert(res.json("{bad}") == feather::ResponseJsonError.InvalidJson);
    assert(res.json("") == feather::ResponseJsonError.InvalidJson);
    assert(res.json("{} trailing") == feather::ResponseJsonError.InvalidJson);
    feather::commit_response(res, raw);
    assert(raw.body == "still-keep");
    assert(get_header(raw.headers, "content-type") == "text/plain");
    assert(get_header(raw.headers, "x-keep") == "yes");

    var large: u8[..MAX_HTTP_BODY_LEN + 1] = [];
    for i in (MAX_HTTP_BODY_LEN + 1) {
        large.push(65);
    }
    assert(res.json(large) == feather::ResponseJsonError.TooLarge);
    feather::commit_response(res, raw);
    assert(raw.body == "still-keep");
    assert(get_header(raw.headers, "content-type") == "text/plain");
    assert(raw.status == 202);
}

fn test_response_empty_binary_and_wrapped_state() {
    var res = feather::new_response(200);
    assert(res.send("abc") == feather::ResponseBodyError.Ok);
    assert(res.send("") == feather::ResponseBodyError.Ok);
    var raw = new_response(0);
    feather::commit_response(res, raw);
    assert(raw.body.len == 0);

    var binary: u8[..4] = [];
    binary.push(0);
    binary.push(255);
    binary.push(65);
    binary.push(0);
    assert(res.send(binary) == feather::ResponseBodyError.Ok);
    feather::commit_response(res, raw);
    assert(raw.body.len == 4);
    assert(raw.body[0] == 0);
    assert(raw.body[1] == 255);
    assert(raw.body[2] == 65);
    assert(raw.body[3] == 0);

    var initial = new_response(202);
    add_header(initial.headers, "X-Init", "yes");
    set_body(initial, "base");
    var wrapped = feather::wrap_response(initial);
    assert(wrapped.status(204) == feather::ResponseStatusError.Ok);
    assert(wrapped.send("") == feather::ResponseBodyError.Ok);
    var out = new_response(500);
    feather::commit_response(wrapped, out);
    assert(out.status == 204);
    assert(get_header(out.headers, "x-init") == "yes");
    assert(out.body.len == 0);
}

fn facade_home_handler(req: feather::Request&, res: feather::Response&) {
    assert(req.method() == HttpMethod.Get);
    assert(req.path() == "/");
    assert(res.status(200) == feather::ResponseStatusError.Ok);
    assert(res.content_type("text/plain") == HttpHeaderError.Ok);
    assert(res.header("X-Facade", "home") == HttpHeaderError.Ok);
    assert(res.send("Home") == feather::ResponseBodyError.Ok);
}

fn facade_param_handler(req: feather::Request&, res: feather::Response&) {
    assert(res.send(req.param("name")) == feather::ResponseBodyError.Ok);
}

fn facade_query_handler(req: feather::Request&, res: feather::Response&) {
    var scratch = QueryParams { items: [] };
    let result = req.query("q", scratch);
    assert(result.status == QueryParseStatus.Ok);
    if result.found && result.has_value {
        assert(res.send(result.value) == feather::ResponseBodyError.Ok);
    } else {
        assert(res.send("missing") == feather::ResponseBodyError.Ok);
    }
}

fn facade_echo_handler(req: feather::Request&, res: feather::Response&) {
    assert(req.header("X-Test") == "yes");
    assert(res.send(req.body()) == feather::ResponseBodyError.Ok);
}

fn facade_test_dispatch(
    handler: FacadeTestHandler,
    request: HttpRequest&,
    params: const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    var req = feather::new_request(request, params);
    var res = feather::wrap_response(response);

    if handler == FacadeTestHandler.Home {
        facade_home_handler(req, res);
    } else if handler == FacadeTestHandler.Param {
        facade_param_handler(req, res);
    } else if handler == FacadeTestHandler.Query {
        facade_query_handler(req, res);
    } else if handler == FacadeTestHandler.Echo {
        facade_echo_handler(req, res);
    } else {
        return HandlerResult.Error;
    }

    feather::commit_response(res, response);
    return HandlerResult.Ok;
}

fn facade_test_middleware(
    middleware: FacadeTestMiddleware,
    phase: MiddlewarePhase,
    request: HttpRequest&,
    response: HttpResponse&
) -> MiddlewareAction {
    return MiddlewareAction.Continue;
}

fn test_dispatch_integration() {
    var app: Router<FacadeTestHandler, FacadeTestMiddleware> =
        feather::create<FacadeTestHandler, FacadeTestMiddleware>();
    assert(app.get("/", FacadeTestHandler.Home) == RouterError.Ok);
    assert(app.get("/files/:name", FacadeTestHandler.Param) == RouterError.Ok);
    assert(app.get("/search", FacadeTestHandler.Query) == RouterError.Ok);
    assert(app.post("/echo", FacadeTestHandler.Echo) == RouterError.Ok);

    var request = make_request(HttpMethod.Get, "/");
    var response = new_response(500);
    let home_outcome = dispatch_request(
        app,
        request,
        response,
        facade_test_dispatch,
        facade_test_middleware
    );
    assert(home_outcome == RouteOutcome.Handled);
    assert(response.status == 200);
    assert(get_header(response.headers, "content-type") == "text/plain");
    assert(get_header(response.headers, "x-facade") == "home");
    assert(response.body == "Home");

    var encoded = make_request(HttpMethod.Get, "/files/a%20b");
    var encoded_response = new_response(500);
    let param_outcome = dispatch_request(
        app,
        encoded,
        encoded_response,
        facade_test_dispatch,
        facade_test_middleware
    );
    assert(param_outcome == RouteOutcome.Handled);
    assert(encoded_response.body == "a b");

    var query = make_request(HttpMethod.Get, "/search?q=Ada+Lovelace");
    var query_response = new_response(500);
    let query_outcome = dispatch_request(
        app,
        query,
        query_response,
        facade_test_dispatch,
        facade_test_middleware
    );
    assert(query_outcome == RouteOutcome.Handled);
    assert(query_response.body == "Ada Lovelace");

    var echo = make_request(HttpMethod.Post, "/echo");
    echo.body.push(0);
    echo.body.push(255);
    echo.body.push(65);
    add_header(echo.headers, "X-Test", "yes");
    var echo_response = new_response(500);
    let echo_outcome = dispatch_request(
        app,
        echo,
        echo_response,
        facade_test_dispatch,
        facade_test_middleware
    );
    assert(echo_outcome == RouteOutcome.Handled);
    assert(echo_response.body.len == 3);
    assert(echo_response.body[0] == 0);
    assert(echo_response.body[1] == 255);
    assert(echo_response.body[2] == 65);
}

fn main() {
    test_request_accessors();
    test_request_empty_and_binary_body();
    test_request_query();
    test_request_query_too_many();
    test_response_mutations_and_errors();
    test_response_body_boundaries();
    test_response_json_helper();
    test_response_empty_binary_and_wrapped_state();
    test_dispatch_integration();
    print("request/response facade tests passed\n");
}
