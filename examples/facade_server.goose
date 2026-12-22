import feather from "../src";
import os;
import std;

enum FacadeHandler {
    Home,
    About,
    Greet,
    Echo
}

enum FacadeMiddleware {
    None
}

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    assert(res.status(200) == feather::ResponseStatusError.Ok);
    assert(res.content_type("text/plain") == HttpHeaderError.Ok);
    assert(res.send("Hello, World!") == feather::ResponseBodyError.Ok);
}

fn AboutHandler(req: feather::Request&, res: feather::Response&) {
    assert(res.status(200) == feather::ResponseStatusError.Ok);
    assert(res.content_type("text/plain") == HttpHeaderError.Ok);
    assert(res.send("Welcome to Feather!") == feather::ResponseBodyError.Ok);
}

fn GreetHandler(req: feather::Request&, res: feather::Response&) {
    var scratch = QueryParams { items: [] };
    let title = req.query("title", scratch);
    if title.status != QueryParseStatus.Ok {
        assert(res.status(400) == feather::ResponseStatusError.Ok);
        assert(res.content_type("text/plain") == HttpHeaderError.Ok);
        assert(res.send("invalid query") == feather::ResponseBodyError.Ok);
        return;
    }

    var body: u8[..256] = [];
    body.append("Hello, ");
    if title.found && title.has_value {
        body.append(title.value);
        body.push(32);
    }
    body.append(req.param("name"));
    if req.has_header("X-Client") {
        body.append(" [");
        body.append(req.header("X-Client"));
        body.append("]");
    }

    assert(res.status(200) == feather::ResponseStatusError.Ok);
    assert(res.content_type("text/plain") == HttpHeaderError.Ok);
    assert(res.send(body) == feather::ResponseBodyError.Ok);
}

fn EchoHandler(req: feather::Request&, res: feather::Response&) {
    assert(req.header("X-Test") == "yes");
    assert(res.content_type("application/octet-stream") == HttpHeaderError.Ok);
    assert(res.send(req.body()) == feather::ResponseBodyError.Ok);
}

fn facade_handler(
    handler: FacadeHandler,
    request: HttpRequest&,
    params: const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    var req = feather::new_request(request, params);
    var res = feather::wrap_response(response);

    if handler == FacadeHandler.Home {
        HomeHandler(req, res);
    } else if handler == FacadeHandler.About {
        AboutHandler(req, res);
    } else if handler == FacadeHandler.Greet {
        GreetHandler(req, res);
    } else if handler == FacadeHandler.Echo {
        EchoHandler(req, res);
    } else {
        return HandlerResult.Error;
    }

    feather::commit_response(res, response);
    return HandlerResult.Ok;
}

fn facade_middleware(
    middleware: FacadeMiddleware,
    phase: MiddlewarePhase,
    request: HttpRequest&,
    response: HttpResponse&
) -> MiddlewareAction {
    return MiddlewareAction.Continue;
}

fn main() {
    var requested_port: i64 = 8080;
    if arg_count() > 1 {
        var port_text: u8[>..] = [];
        arg(1, port_text);
        let parsed, ok = parse_int(port_text);
        if !ok || parsed < 0 || parsed > 65535 {
            print("Usage: facade_server [port]\n");
            return;
        }
        requested_port = parsed;
    }

    var app: Router<FacadeHandler, FacadeMiddleware> =
        feather::create<FacadeHandler, FacadeMiddleware>();
    assert(app.get("/", FacadeHandler.Home) == RouterError.Ok);
    assert(app.get("/about", FacadeHandler.About) == RouterError.Ok);
    assert(app.get("/hello/:name", FacadeHandler.Greet) == RouterError.Ok);
    assert(app.post("/echo", FacadeHandler.Echo) == RouterError.Ok);

    var config = default_server_config();
    config.port = requested_port as i32;

    print("Feather facade example listening on http://", config.bind_address, ":", config.port, "\n");
    flush_stdout();

    var error: i64 = 0;
    if !app.listen_config(config, error, facade_handler, facade_middleware) {
        print("Server failed: ", error, "\n");
    }
}
