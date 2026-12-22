import feather from "../../src";
import os;
import std;

enum BenchHandler {
    Plain,
    Json,
    User,
    Echo,
    Search
}

enum BenchMiddleware {
    Noop
}

fn bench_handler(
    handler:  BenchHandler,
    request:  HttpRequest&,
    params:   const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    if handler == BenchHandler.Plain {
        set_body(response, "ok");
        return HandlerResult.Ok;
    }
    if handler == BenchHandler.Json {
        set_header(response, "Content-Type", "application/json");
        set_body(response, "{\"ok\":true,\"service\":\"feather\"}");
        return HandlerResult.Ok;
    }
    if handler == BenchHandler.User {
        set_body(response, get_route_param(params, "id"));
        return HandlerResult.Ok;
    }
    if handler == BenchHandler.Echo {
        set_body(response, request.body);
        return HandlerResult.Ok;
    }
    if handler == BenchHandler.Search {
        var query: QueryParams = QueryParams { items: [] };
        if parse_query(request.target, query) != QueryParseStatus.Ok {
            return HandlerResult.Error;
        }
        set_body(response, get_query_param(query, "q"));
        return HandlerResult.Ok;
    }
    return HandlerResult.Error;
}

fn bench_middleware(
    middleware: BenchMiddleware,
    phase:      MiddlewarePhase,
    request:    HttpRequest&,
    response:   HttpResponse&
) -> MiddlewareAction {
    return MiddlewareAction.Continue;
}

fn main() {
    var port: i64 = 18200;
    if arg_count() > 1 {
        var text: u8[>..] = [];
        arg(1, text);
        let parsed, ok = parse_int(text);
        if !ok || parsed < 0 || parsed > 65535 {
            print("usage: bench_server [port]\n");
            return;
        }
        port = parsed;
    }

    var app: Router<BenchHandler, BenchMiddleware> = new_router<BenchHandler, BenchMiddleware>();
    assert(app.get("/plain", BenchHandler.Plain) == RouterError.Ok);
    assert(app.get("/json", BenchHandler.Json) == RouterError.Ok);
    assert(app.get("/users/:id", BenchHandler.User) == RouterError.Ok);
    assert(app.post("/echo", BenchHandler.Echo) == RouterError.Ok);
    assert(app.get("/search", BenchHandler.Search) == RouterError.Ok);
    assert(app.use(BenchMiddleware.Noop) == RouterError.Ok);

    var config = default_server_config();
    config.port = port as i32;
    if validate_server_config(config) != ServerConfigError.Ok {
        print("invalid server config\n");
        return;
    }

    var error: i64 = 0;
    if !tcp_init(error) {
        print("tcp_init failed: ", error, "\n");
        return;
    }
    var listener: u64 = 0;
    var bound_port: i32 = 0;
    if !tcp_listen_ipv4(0x7F000001, config.port, listener, bound_port, error) {
        print("listen failed: ", error, "\n");
        tcp_cleanup(error);
        return;
    }
    print("BENCH_SERVER_READY port=", bound_port, "\n");
    flush_stdout();

    while true {
        var connection_error: i64 = 0;
        if !serve_routed_once_config(
            listener,
            app,
            config,
            connection_error,
            bench_handler,
            bench_middleware
        ) {
            break;
        }
    }

    tcp_close(listener, error);
    tcp_cleanup(error);
}
