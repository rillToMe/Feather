import feather from "../src";
import std;

enum TestHandler {
    Root,
    Users,
    User,
    CreateUser,
    Method,
    HeadBody,
    HeadExplicit,
    Options,
    Fail,
    HeaderCheck
}

enum TestMiddleware {
    One,
    Two,
    Early,
    ErrorBefore,
    ErrorAfter
}

fn middleware_label(middleware: TestMiddleware) -> const u8[:] {
    if middleware == TestMiddleware.One { return "1"; }
    if middleware == TestMiddleware.Two { return "2"; }
    if middleware == TestMiddleware.Early { return "E"; }
    if middleware == TestMiddleware.ErrorBefore { return "B"; }
    return "R";
}

fn make_request(method: HttpMethod, target: const u8[:]) -> HttpRequest {
    var request = HttpRequest {
        method:  method,
        target:  "",
        version: HttpVersion.Http11,
        body:    "",
        headers: []
    };
    request.target.append(target);
    add_header(request.headers, "Host", "localhost");
    return request;
}

fn test_handler(
    handler:  TestHandler,
    request:  HttpRequest&,
    params:   const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    if handler == TestHandler.Root {
        set_body(response, "root");
        return HandlerResult.Ok;
    }
    if handler == TestHandler.Users {
        set_body(response, "users");
        return HandlerResult.Ok;
    }
    if handler == TestHandler.User {
        let id = get_route_param(params, "id");
        set_header(response, "X-User-Id", id);
        set_body(response, id);
        return HandlerResult.Ok;
    }
    if handler == TestHandler.CreateUser {
        response.status = 201;
        set_header(response, "Content-Type", "text/plain");
        set_body(response, "created:");
        response.body.append(request.body);
        return HandlerResult.Ok;
    }
    if handler == TestHandler.Method {
        set_body(response, http_method_name(request.method));
        return HandlerResult.Ok;
    }
    if handler == TestHandler.HeadBody {
        set_body(response, "hello");
        return HandlerResult.Ok;
    }
    if handler == TestHandler.HeadExplicit {
        set_header(response, "X-Head", "explicit");
        set_body(response, "head-body");
        return HandlerResult.Ok;
    }
    if handler == TestHandler.Options {
        response.status = 204;
        set_header(response, "Allow", "GET, HEAD, OPTIONS");
        return HandlerResult.Ok;
    }
    if handler == TestHandler.Fail {
        return HandlerResult.Error;
    }
    if handler == TestHandler.HeaderCheck {
        set_body(response, get_header(request.headers, "X-Pre"));
        set_header(response, "X-Handler-Ran", "yes");
        return HandlerResult.Ok;
    }
    return HandlerResult.Ok;
}

fn test_all_methods() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/m", TestHandler.Method) == RouterError.Ok);
    assert(app.post("/m", TestHandler.Method) == RouterError.Ok);
    assert(app.put("/m", TestHandler.Method) == RouterError.Ok);
    assert(app.patch("/m", TestHandler.Method) == RouterError.Ok);
    assert(app.delete("/m", TestHandler.Method) == RouterError.Ok);
    assert(app.head("/m", TestHandler.Method) == RouterError.Ok);
    assert(app.options("/m", TestHandler.Method) == RouterError.Ok);

    let methods: HttpMethod[7] = [
        HttpMethod.Get,
        HttpMethod.Post,
        HttpMethod.Put,
        HttpMethod.Patch,
        HttpMethod.Delete,
        HttpMethod.Head,
        HttpMethod.Options
    ];
    for i in 7 {
        var request = make_request(methods[i], "/m");
        var response = new_response(200);
        let outcome = dispatch_request(app, request, response, test_handler, noop_middleware);
        assert(outcome == RouteOutcome.Handled);
        assert(response.status == 200);
        assert(response.body == http_method_name(methods[i]));
    }
}

fn noop_middleware(
    middleware: TestMiddleware,
    phase:      MiddlewarePhase,
    request:    HttpRequest&,
    response:   HttpResponse&
) -> MiddlewareAction {
    return MiddlewareAction.Continue;
}

fn test_static_param_and_root_routes() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/", TestHandler.Root) == RouterError.Ok);
    assert(app.get("/users", TestHandler.Users) == RouterError.Ok);
    assert(app.get("/users/:id", TestHandler.User) == RouterError.Ok);

    var root_request = make_request(HttpMethod.Get, "/");
    var root_response = new_response(200);
    assert(dispatch_request(app, root_request, root_response, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(root_response.body == "root");

    var users_request = make_request(HttpMethod.Get, "/users");
    var users_response = new_response(200);
    assert(dispatch_request(app, users_request, users_response, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(users_response.body == "users");

    var user_request = make_request(HttpMethod.Get, "/users/42?include=posts");
    let user_match = match_route(app, HttpMethod.Get, user_request.target);
    assert(user_match.status == RouteMatchStatus.Matched);
    assert(get_route_param(user_match.params, "id") == "42");
    var user_response = new_response(200);
    assert(dispatch_request(app, user_request, user_response, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(user_response.body == "42");
    assert(get_header(user_response.headers, "X-User-Id") == "42");
}

fn test_multiple_route_parameters() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/teams/:team/users/:id", TestHandler.User) == RouterError.Ok);

    let matched = match_route(app, HttpMethod.Get, "/teams/red/users/42?x=1");
    assert(matched.status == RouteMatchStatus.Matched);
    assert(get_route_param(matched.params, "team") == "red");
    assert(get_route_param(matched.params, "id") == "42");
    assert(get_route_param(matched.params, "missing") == "");

    var request = make_request(HttpMethod.Get, "/teams/red/users/42");
    var response = new_response(200);
    assert(dispatch_request(app, request, response, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(response.body == "42");
}

fn test_query_and_path_decoding() {
    var query: QueryParams = QueryParams { items: [] };
    assert(parse_query("/x?a=one+two&flag&empty=&dup=first&dup=last&encoded=%2F&&", query) == QueryParseStatus.Ok);
    assert(query.items.len == 6);
    assert(get_query_param(query, "a") == "one two");
    assert(get_query_param(query, "flag") == "");
    assert(!query.items[1].has_value);
    assert(query.items[2].has_value);
    assert(query.items[2].value.len == 0);
    assert(query.items[0].has_value);
    assert(get_query_param(query, "dup") == "first");
    assert(get_query_param(query, "encoded") == "/");
    assert(parse_query("/x?bad=%2", query) == QueryParseStatus.MalformedEncoding);
    assert(query.items.len == 0);
    assert(parse_query("/x?bad=%GG", query) == QueryParseStatus.MalformedEncoding);

    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/files/:name", TestHandler.User) == RouterError.Ok);
    let encoded = match_route(app, HttpMethod.Get, "/files/a%20b");
    assert(encoded.status == RouteMatchStatus.Matched);
    assert(get_route_param(encoded.params, "name") == "a b");
    assert(match_route(app, HttpMethod.Get, "/files/a%2Fb").status == RouteMatchStatus.NotFound);
    assert(match_route(app, HttpMethod.Get, "/files/a%GG").status == RouteMatchStatus.NotFound);
}

fn test_trailing_slash_policy() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/", TestHandler.Root) == RouterError.Ok);
    assert(app.get("/trail", TestHandler.Root) == RouterError.Ok);
    assert(app.get("/trail/", TestHandler.Users) == RouterError.Ok);
    assert(app.get("/users/:id", TestHandler.User) == RouterError.Ok);

    var r1 = make_request(HttpMethod.Get, "/trail");
    var out1 = new_response(200);
    assert(dispatch_request(app, r1, out1, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(out1.body == "root");

    var r2 = make_request(HttpMethod.Get, "/trail/");
    var out2 = new_response(200);
    assert(dispatch_request(app, r2, out2, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(out2.body == "users");

    var r3 = make_request(HttpMethod.Get, "/trail?x=1");
    var out3 = new_response(200);
    assert(dispatch_request(app, r3, out3, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(out3.body == "root");

    var r4 = make_request(HttpMethod.Get, "/trail/?x=1");
    var out4 = new_response(200);
    assert(dispatch_request(app, r4, out4, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(out4.body == "users");

    var r5 = make_request(HttpMethod.Get, "/trail//");
    var out5 = new_response(200);
    assert(dispatch_request(app, r5, out5, test_handler, noop_middleware) == RouteOutcome.NotFound);
    assert(out5.status == 404);

    var r6 = make_request(HttpMethod.Get, "/users/42/");
    var out6 = new_response(200);
    assert(dispatch_request(app, r6, out6, test_handler, noop_middleware) == RouteOutcome.NotFound);
    assert(out6.status == 404);

    var r7 = make_request(HttpMethod.Get, "/users/");
    var out7 = new_response(200);
    assert(dispatch_request(app, r7, out7, test_handler, noop_middleware) == RouteOutcome.NotFound);
    assert(out7.status == 404);

    var r8 = make_request(HttpMethod.Get, "/?x=1");
    var out8 = new_response(200);
    assert(dispatch_request(app, r8, out8, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(out8.body == "root");
}

fn test_overlapping_prefixes_and_order() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/api", TestHandler.Root) == RouterError.Ok);
    assert(app.get("/api/users", TestHandler.Users) == RouterError.Ok);
    assert(app.get("/api/users/:id", TestHandler.User) == RouterError.Ok);

    var r1 = make_request(HttpMethod.Get, "/api");
    var out1 = new_response(200);
    assert(dispatch_request(app, r1, out1, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(out1.body == "root");

    var r2 = make_request(HttpMethod.Get, "/api/users");
    var out2 = new_response(200);
    assert(dispatch_request(app, r2, out2, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(out2.body == "users");

    var r3 = make_request(HttpMethod.Get, "/api/users/7");
    var out3 = new_response(200);
    assert(dispatch_request(app, r3, out3, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(out3.body == "7");

    var r4 = make_request(HttpMethod.Get, "/api/users/7/extra");
    var out4 = new_response(200);
    assert(dispatch_request(app, r4, out4, test_handler, noop_middleware) == RouteOutcome.NotFound);

    var param_first: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(param_first.get("/users/:id", TestHandler.User) == RouterError.Ok);
    assert(param_first.get("/users/me", TestHandler.Users) == RouterError.Ok);
    var pr = make_request(HttpMethod.Get, "/users/me");
    var pout = new_response(200);
    assert(dispatch_request(param_first, pr, pout, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(pout.body == "users");

    var method_precedence: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(method_precedence.post("/items/:id", TestHandler.CreateUser) == RouterError.Ok);
    assert(method_precedence.get("/items/static", TestHandler.Users) == RouterError.Ok);
    let selected = match_route(method_precedence, HttpMethod.Post, "/items/static");
    assert(selected.status == RouteMatchStatus.MethodNotAllowed);
    assert(selected.allow == (ROUTE_ALLOW_GET | ROUTE_ALLOW_HEAD | ROUTE_ALLOW_OPTIONS));

    var static_first: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(static_first.get("/users/me", TestHandler.Users) == RouterError.Ok);
    assert(static_first.get("/users/:id", TestHandler.User) == RouterError.Ok);
    var sr = make_request(HttpMethod.Get, "/users/me");
    var sout = new_response(200);
    assert(dispatch_request(static_first, sr, sout, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(sout.body == "users");
}

fn test_not_found_and_method_not_allowed() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/allow", TestHandler.Root) == RouterError.Ok);
    assert(app.post("/allow", TestHandler.CreateUser) == RouterError.Ok);
    assert(app.put("/allow", TestHandler.Method) == RouterError.Ok);
    assert(app.patch("/allow", TestHandler.Method) == RouterError.Ok);
    assert(app.delete("/allow", TestHandler.Method) == RouterError.Ok);
    assert(app.options("/allow", TestHandler.Options) == RouterError.Ok);

    var missing_request = make_request(HttpMethod.Get, "/missing");
    var missing_response = new_response(200);
    let missing_outcome = dispatch_request(app, missing_request, missing_response, test_handler, noop_middleware);
    assert(missing_outcome == RouteOutcome.NotFound);
    assert(missing_response.status == 404);
    assert(missing_response.body == "Not Found");
    assert(get_header(missing_response.headers, "Content-Type") == "text/plain");
    assert(get_header(missing_response.headers, "Connection") == "close");

    var method_request = make_request(HttpMethod.Trace, "/allow");
    var method_response = new_response(200);
    let method_outcome = dispatch_request(app, method_request, method_response, test_handler, noop_middleware);
    assert(method_outcome == RouteOutcome.MethodNotAllowed);
    assert(method_response.status == 405);
    assert(method_response.body == "Method Not Allowed");
    assert(get_header(method_response.headers, "Allow") == "GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS");

    var post_only: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(post_only.post("/only", TestHandler.CreateUser) == RouterError.Ok);

    var get_request = make_request(HttpMethod.Get, "/only");
    var get_response = new_response(200);
    assert(dispatch_request(post_only, get_request, get_response, test_handler, noop_middleware) == RouteOutcome.MethodNotAllowed);
    assert(get_response.status == 405);
    assert(get_header(get_response.headers, "Allow") == "POST, OPTIONS");

    var head_request = make_request(HttpMethod.Head, "/only");
    var head_response = new_response(200);
    assert(dispatch_request(post_only, head_request, head_response, test_handler, noop_middleware) == RouteOutcome.MethodNotAllowed);
    assert(head_response.status == 405);
    assert(get_header(head_response.headers, "Allow") == "POST, OPTIONS");

    var out: u8[..512] = [];
    assert(serialize_response(head_response, HttpMethod.Head, out));
    assert(starts_with(out, "HTTP/1.1 405 Method Not Allowed\r\n"));
    let separator = find(out, "\r\n\r\n");
    assert(separator >= 0);
    assert(out.len == separator + 4);
}

fn test_head_behavior() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/head", TestHandler.HeadBody) == RouterError.Ok);
    assert(app.get("/explicit", TestHandler.Root) == RouterError.Ok);
    assert(app.head("/explicit", TestHandler.HeadExplicit) == RouterError.Ok);

    var request = make_request(HttpMethod.Head, "/head");
    var response = new_response(200);
    assert(dispatch_request(app, request, response, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(response.status == 200);
    assert(response.body == "hello");

    var out: u8[..512] = [];
    assert(serialize_response(response, request.method, out));
    assert(out == "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 5\r\n\r\n");

    var explicit_request = make_request(HttpMethod.Head, "/explicit");
    var explicit_response = new_response(200);
    assert(dispatch_request(app, explicit_request, explicit_response, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(explicit_response.body == "head-body");
    assert(get_header(explicit_response.headers, "X-Head") == "explicit");

    var explicit_out: u8[..512] = [];
    assert(serialize_response(explicit_response, HttpMethod.Head, explicit_out));
    assert(find(explicit_out, "X-Head: explicit") >= 0);
    assert(find(explicit_out, "head-body") < 0);

    var get_request = make_request(HttpMethod.Get, "/explicit");
    var get_response = new_response(200);
    assert(dispatch_request(app, get_request, get_response, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(get_response.body == "root");
}

fn test_head_method_parameter_names() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.head("/items/:id", TestHandler.HeadExplicit) == RouterError.Ok);
    assert(app.get("/items/:name", TestHandler.Users) == RouterError.Ok);

    let head_match = match_route(app, HttpMethod.Head, "/items/42");
    assert(head_match.status == RouteMatchStatus.Matched);
    assert(head_match.handler == TestHandler.HeadExplicit);
    assert(get_route_param(head_match.params, "id") == "42");

    let get_match = match_route(app, HttpMethod.Get, "/items/42");
    assert(get_match.handler == TestHandler.Users);
    assert(get_route_param(get_match.params, "name") == "42");

    var fallback: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(fallback.get("/items/:slug", TestHandler.Users) == RouterError.Ok);
    let fallback_match = match_route(fallback, HttpMethod.Head, "/items/hello");
    assert(fallback_match.status == RouteMatchStatus.Matched);
    assert(get_route_param(fallback_match.params, "slug") == "hello");
}

fn test_options_behavior() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.options("/opt", TestHandler.Options) == RouterError.Ok);
    assert(app.get("/get-only", TestHandler.Root) == RouterError.Ok);

    var request = make_request(HttpMethod.Options, "/opt");
    var response = new_response(200);
    assert(dispatch_request(app, request, response, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(response.status == 204);
    assert(get_header(response.headers, "Allow") == "GET, HEAD, OPTIONS");
    assert(response.body.len == 0);

    var other_request = make_request(HttpMethod.Options, "/get-only");
    var other_response = new_response(200);
    assert(dispatch_request(app, other_request, other_response, test_handler, noop_middleware) == RouteOutcome.Handled);
    assert(other_response.status == 204);
    assert(get_header(other_response.headers, "Allow") == "GET, HEAD, OPTIONS");
}

fn test_middleware_order_and_request_response_processing() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/check", TestHandler.HeaderCheck) == RouterError.Ok);
    assert(app.use(TestMiddleware.One) == RouterError.Ok);
    assert(app.use(TestMiddleware.Two) == RouterError.Ok);

    var log: u8[..256] = [];
    fn record_middleware(
        middleware: TestMiddleware,
        phase:      MiddlewarePhase,
        request:    HttpRequest&,
        response:   HttpResponse&
    ) -> MiddlewareAction {
        if phase == MiddlewarePhase.Before {
            log.append("B");
            log.append(middleware_label(middleware));
            if middleware == TestMiddleware.One {
                add_header(request.headers, "X-Pre", "from-one");
            }
        } else {
            log.append("A");
            log.append(middleware_label(middleware));
            if middleware == TestMiddleware.One {
                set_header(response, "X-Post", "from-one");
            }
        }
        return MiddlewareAction.Continue;
    }

    var request = make_request(HttpMethod.Get, "/check");
    var response = new_response(200);
    let outcome = dispatch_request(app, request, response, test_handler, record_middleware);
    assert(outcome == RouteOutcome.Handled);
    assert(log == "B1B2A2A1");
    assert(response.body == "from-one");
    assert(get_header(response.headers, "X-Post") == "from-one");
    assert(get_header(response.headers, "X-Handler-Ran") == "yes");
}

fn test_middleware_early_response() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/", TestHandler.Root) == RouterError.Ok);
    assert(app.use(TestMiddleware.One) == RouterError.Ok);
    assert(app.use(TestMiddleware.Early) == RouterError.Ok);
    assert(app.use(TestMiddleware.Two) == RouterError.Ok);

    var log: u8[..256] = [];
    var handler_called = false;

    fn early_middleware(
        middleware: TestMiddleware,
        phase:      MiddlewarePhase,
        request:    HttpRequest&,
        response:   HttpResponse&
    ) -> MiddlewareAction {
        if phase == MiddlewarePhase.Before {
            log.append("B");
            log.append(middleware_label(middleware));
            if middleware == TestMiddleware.Early {
                response.status = 401;
                set_header(response, "Content-Type", "text/plain");
                set_body(response, "denied");
                return MiddlewareAction.Stop;
            }
            return MiddlewareAction.Continue;
        }

        log.append("A");
        log.append(middleware_label(middleware));
        if middleware == TestMiddleware.One {
            set_header(response, "X-After", "ran");
        }
        return MiddlewareAction.Continue;
    }

    fn early_handler(
        handler:  TestHandler,
        request:  HttpRequest&,
        params:   const RouteParams&,
        response: HttpResponse&
    ) -> HandlerResult {
        handler_called = true;
        set_body(response, "should-not-run");
        return HandlerResult.Ok;
    }

    var request = make_request(HttpMethod.Get, "/");
    var response = new_response(200);
    let outcome = dispatch_request(app, request, response, early_handler, early_middleware);
    assert(outcome == RouteOutcome.MiddlewareStopped);
    assert(log == "B1BEAEA1");
    assert(!handler_called);
    assert(response.status == 401);
    assert(response.body == "denied");
    assert(get_header(response.headers, "X-After") == "ran");
}

fn test_middleware_framework_error_responses() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/known", TestHandler.Root) == RouterError.Ok);
    assert(app.use(TestMiddleware.One) == RouterError.Ok);

    fn error_response_middleware(
        middleware: TestMiddleware,
        phase:      MiddlewarePhase,
        request:    HttpRequest&,
        response:   HttpResponse&
    ) -> MiddlewareAction {
        if phase == MiddlewarePhase.Before {
            set_header(response, "X-Before", "discarded");
            set_body(response, "discarded");
        } else {
            set_header(response, "X-After", "kept");
        }
        return MiddlewareAction.Continue;
    }

    var missing_request = make_request(HttpMethod.Get, "/missing");
    var missing_response = new_response(200);
    assert(dispatch_request(app, missing_request, missing_response, test_handler, error_response_middleware) == RouteOutcome.NotFound);
    assert(missing_response.status == 404);
    assert(missing_response.body == "Not Found");
    assert(get_header(missing_response.headers, "X-Before") == "");
    assert(get_header(missing_response.headers, "X-After") == "kept");

    var method_request = make_request(HttpMethod.Post, "/known");
    var method_response = new_response(200);
    assert(dispatch_request(app, method_request, method_response, test_handler, error_response_middleware) == RouteOutcome.MethodNotAllowed);
    assert(method_response.status == 405);
    assert(get_header(method_response.headers, "X-Before") == "");
    assert(get_header(method_response.headers, "X-After") == "kept");
}

fn test_middleware_error_behavior() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/", TestHandler.Root) == RouterError.Ok);
    assert(app.use(TestMiddleware.One) == RouterError.Ok);
    assert(app.use(TestMiddleware.ErrorBefore) == RouterError.Ok);
    assert(app.use(TestMiddleware.Two) == RouterError.Ok);

    var log: u8[..256] = [];
    var handler_called = false;

    fn error_before_middleware(
        middleware: TestMiddleware,
        phase:      MiddlewarePhase,
        request:    HttpRequest&,
        response:   HttpResponse&
    ) -> MiddlewareAction {
        if phase == MiddlewarePhase.Before {
            log.append("B");
            log.append(middleware_label(middleware));
            if middleware == TestMiddleware.ErrorBefore {
                return MiddlewareAction.Error;
            }
            return MiddlewareAction.Continue;
        }
        log.append("A");
        log.append(middleware_label(middleware));
        return MiddlewareAction.Continue;
    }

    fn failing_handler(
        handler:  TestHandler,
        request:  HttpRequest&,
        params:   const RouteParams&,
        response: HttpResponse&
    ) -> HandlerResult {
        handler_called = true;
        return HandlerResult.Ok;
    }

    var request = make_request(HttpMethod.Get, "/");
    var response = new_response(200);
    let outcome = dispatch_request(app, request, response, failing_handler, error_before_middleware);
    assert(outcome == RouteOutcome.Error);
    assert(log == "B1BBABA1");
    assert(!handler_called);
    assert(response.status == 500);
    assert(response.body == "Internal Server Error");
    assert(get_header(response.headers, "Content-Type") == "text/plain");

    var handler_app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(handler_app.get("/", TestHandler.Fail) == RouterError.Ok);
    assert(handler_app.use(TestMiddleware.One) == RouterError.Ok);

    var handler_log: u8[..128] = [];
    fn trace_middleware(
        middleware: TestMiddleware,
        phase:      MiddlewarePhase,
        request:    HttpRequest&,
        response:   HttpResponse&
    ) -> MiddlewareAction {
        if phase == MiddlewarePhase.Before {
            handler_log.append("B");
        } else {
            handler_log.append("A");
        }
        return MiddlewareAction.Continue;
    }

    var fail_request = make_request(HttpMethod.Get, "/");
    var fail_response = new_response(200);
    let fail_outcome = dispatch_request(handler_app, fail_request, fail_response, test_handler, trace_middleware);
    assert(fail_outcome == RouteOutcome.Error);
    assert(handler_log == "BA");
    assert(fail_response.status == 500);
    assert(fail_response.body == "Internal Server Error");

    var after_app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(after_app.get("/", TestHandler.Root) == RouterError.Ok);
    assert(after_app.use(TestMiddleware.One) == RouterError.Ok);
    assert(after_app.use(TestMiddleware.ErrorAfter) == RouterError.Ok);
    assert(after_app.use(TestMiddleware.Two) == RouterError.Ok);

    var after_log: u8[..128] = [];
    fn error_after_middleware(
        middleware: TestMiddleware,
        phase:      MiddlewarePhase,
        request:    HttpRequest&,
        response:   HttpResponse&
    ) -> MiddlewareAction {
        if phase == MiddlewarePhase.Before {
            after_log.append("B");
            after_log.append(middleware_label(middleware));
            return MiddlewareAction.Continue;
        }
        after_log.append("A");
        after_log.append(middleware_label(middleware));
        if middleware == TestMiddleware.ErrorAfter {
            return MiddlewareAction.Error;
        }
        return MiddlewareAction.Continue;
    }

    var after_request = make_request(HttpMethod.Get, "/");
    var after_response = new_response(200);
    let after_outcome = dispatch_request(after_app, after_request, after_response, test_handler, error_after_middleware);
    assert(after_outcome == RouteOutcome.Error);
    assert(after_log == "B1BRB2A2AR");
    assert(after_response.status == 500);
    assert(after_response.body == "Internal Server Error");
}

fn test_duplicate_and_invalid_routes() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/users", TestHandler.Users) == RouterError.Ok);
    assert(app.get("/users", TestHandler.Root) == RouterError.DuplicateRoute);
    assert(app.post("/users", TestHandler.CreateUser) == RouterError.Ok);
    assert(app.get("/users/:id", TestHandler.User) == RouterError.Ok);
    assert(app.get("/users/:name", TestHandler.Root) == RouterError.DuplicateRoute);
    assert(app.head("/users", TestHandler.HeadExplicit) == RouterError.Ok);
    assert(app.get("/users/:id", TestHandler.Root) == RouterError.DuplicateRoute);
    assert(app.routes.len == 4);

    let before = app.routes.len;
    assert(app.get("", TestHandler.Root) == RouterError.InvalidPattern);
    assert(app.get("users", TestHandler.Root) == RouterError.InvalidPattern);
    assert(app.get("//", TestHandler.Root) == RouterError.InvalidPattern);
    assert(app.get("/users//x", TestHandler.Root) == RouterError.InvalidPattern);
    assert(app.get("/:", TestHandler.Root) == RouterError.InvalidPattern);
    assert(app.get("/users/:", TestHandler.Root) == RouterError.InvalidPattern);
    assert(app.get("/users/:bad-name", TestHandler.Root) == RouterError.InvalidPattern);
    assert(app.get("/users/:id/:id", TestHandler.Root) == RouterError.InvalidPattern);
    assert(app.get("/search?q=1", TestHandler.Root) == RouterError.InvalidPattern);
    assert(app.get("/a/:p1/:p2/:p3/:p4/:p5/:p6/:p7/:p8/:p9", TestHandler.Root) == RouterError.InvalidPattern);
    assert(app.get("/valid/", TestHandler.Root) == RouterError.Ok);
    assert(app.get("/valid/:id/", TestHandler.User) == RouterError.Ok);
    assert(app.routes.len == before + 2);

    let after_valid = app.routes.len;
    assert(route(app, HttpMethod.Connect, "/connect", TestHandler.Root) == RouterError.UnsupportedMethod);
    assert(route(app, HttpMethod.Trace, "/trace", TestHandler.Root) == RouterError.UnsupportedMethod);
    assert(app.routes.len == after_valid);
}

fn test_middleware_capacity() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    for i in MAX_MIDDLEWARE {
        assert(app.use(TestMiddleware.One) == RouterError.Ok);
    }
    assert(app.use(TestMiddleware.Two) == RouterError.TooManyMiddleware);
    assert(app.middleware.len == MAX_MIDDLEWARE);
}

fn read_until_close(
    connection: u64,
    out:        u8[>..]&,
    out_error:  i64&
) -> bool {
    var buffer: u8[..1024] = [];
    buffer.resize(1024, 0);

    loop {
        let n = tcp_recv(connection, buffer[0..1024], out_error);
        if n < 0 {
            return false;
        }
        if n == 0 {
            return true;
        }
        out.append(buffer[0..n]);
    }
}

fn open_listener(out_port: i32&, out_error: i64&) -> u64 {
    var listener: u64 = 0;
    assert(tcp_listen(0, listener, out_port, out_error));
    assert(out_error == TCP_ERROR_NONE);
    assert(listener != 0);
    assert(out_port > 0);
    return listener;
}

fn test_routed_server_over_tcp() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(app.get("/users/:id", TestHandler.User) == RouterError.Ok);
    assert(app.get("/head", TestHandler.HeadBody) == RouterError.Ok);
    assert(app.post("/users", TestHandler.CreateUser) == RouterError.Ok);
    assert(app.options("/opt", TestHandler.Options) == RouterError.Ok);

    var error: i64 = 0;
    assert(tcp_init(error));
    var port: i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET /users/42 HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    var server_error: i64 = 0;
    assert(serve_routed_once(listener, app, server_error, test_handler, noop_middleware));
    assert(server_error == TCP_ERROR_NONE);
    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(response, "HTTP/1.1 200 OK\r\n"));
    assert(find(response, "X-User-Id: 42\r\n") >= 0);
    assert(find(response, "\r\n\r\n42") >= 0);
    assert(tcp_close(client, error));

    var head_client: u64 = 0;
    assert(tcp_connect(port, head_client, error));
    assert(tcp_send(head_client, "HEAD /head HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    assert(serve_routed_once(listener, app, server_error, test_handler, noop_middleware));
    assert(server_error == TCP_ERROR_NONE);
    var head_response: u8[>..] = [];
    assert(read_until_close(head_client, head_response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(head_response, "HTTP/1.1 200 OK\r\n"));
    assert(find(head_response, "Content-Length: 5\r\n") >= 0);
    assert(find(head_response, "hello") < 0);
    assert(tcp_close(head_client, error));

    var post_client: u64 = 0;
    assert(tcp_connect(port, post_client, error));
    assert(tcp_send(post_client, "POST /users HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n\r\nalice", error));
    assert(serve_routed_once(listener, app, server_error, test_handler, noop_middleware));
    assert(server_error == TCP_ERROR_NONE);
    var post_response: u8[>..] = [];
    assert(read_until_close(post_client, post_response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(post_response, "HTTP/1.1 201 Created\r\n"));
    assert(find(post_response, "\r\n\r\ncreated:alice") >= 0);
    assert(tcp_close(post_client, error));

    var trace_client: u64 = 0;
    assert(tcp_connect(port, trace_client, error));
    assert(tcp_send(trace_client, "TRACE /users/42 HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    assert(serve_routed_once(listener, app, server_error, test_handler, noop_middleware));
    assert(server_error == TCP_ERROR_NONE);
    var trace_response: u8[>..] = [];
    assert(read_until_close(trace_client, trace_response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(trace_response, "HTTP/1.1 405 Method Not Allowed\r\n"));
    assert(find(trace_response, "Allow: GET, HEAD, OPTIONS\r\n") >= 0);
    assert(tcp_close(trace_client, error));

    var options_client: u64 = 0;
    assert(tcp_connect(port, options_client, error));
    assert(tcp_send(options_client, "OPTIONS /opt HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    assert(serve_routed_once(listener, app, server_error, test_handler, noop_middleware));
    assert(server_error == TCP_ERROR_NONE);
    var options_response: u8[>..] = [];
    assert(read_until_close(options_client, options_response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(options_response, "HTTP/1.1 204 No Content\r\n"));
    assert(find(options_response, "Allow: GET, HEAD, OPTIONS\r\n") >= 0);
    assert(tcp_close(options_client, error));

    assert(tcp_close(listener, error));
    assert(tcp_cleanup(error));
}

fn test_listen_failure_returns_false() {
    var app: Router<TestHandler, TestMiddleware> = new_router<TestHandler, TestMiddleware>();
    assert(!app.listen(70000, test_handler, noop_middleware));
}

fn main() {
    test_all_methods();
    test_static_param_and_root_routes();
    test_multiple_route_parameters();
    test_query_and_path_decoding();
    test_trailing_slash_policy();
    test_overlapping_prefixes_and_order();
    test_not_found_and_method_not_allowed();
    test_head_behavior();
    test_head_method_parameter_names();
    test_options_behavior();
    test_middleware_order_and_request_response_processing();
    test_middleware_early_response();
    test_middleware_framework_error_responses();
    test_middleware_error_behavior();
    test_duplicate_and_invalid_routes();
    test_middleware_capacity();
    test_routed_server_over_tcp();
    test_listen_failure_returns_false();
    print("All router tests passed");
}
