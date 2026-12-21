import feather from "../src";

enum CurlHandler {
    Static,
    Item,
    Create
}

enum CurlMiddleware {
    Headers
}

fn curl_handler(
    handler:  CurlHandler,
    request:  HttpRequest&,
    params:   const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    if handler == CurlHandler.Static {
        set_body(response, "static");
    } else if handler == CurlHandler.Item {
        var query: QueryParams = QueryParams { items: [] };
        if parse_query(request.target, query) != QueryParseStatus.Ok {
            return HandlerResult.Error;
        }
        set_body(response, get_route_param(params, "id"));
        response.body.append("|");
        response.body.append(get_query_param(query, "q"));
        response.body.append("|");
        response.body.append(get_query_param(query, "flag"));
    } else {
        set_body(response, "created");
    }
    return HandlerResult.Ok;
}

fn curl_middleware(
    middleware: CurlMiddleware,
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

fn main() {
    var app: Router<CurlHandler, CurlMiddleware> = new_router<CurlHandler, CurlMiddleware>();
    assert(app.get("/items/:id", CurlHandler.Item) == RouterError.Ok);
    assert(app.get("/items/static", CurlHandler.Static) == RouterError.Ok);
    assert(app.get("/static-only", CurlHandler.Static) == RouterError.Ok);
    assert(app.get("/items/:id", CurlHandler.Item) == RouterError.DuplicateRoute);
    assert(app.post("/items/:id", CurlHandler.Create) == RouterError.Ok);
    assert(app.use(CurlMiddleware.Headers) == RouterError.Ok);
    assert(app.listen(18081, curl_handler, curl_middleware));
}
