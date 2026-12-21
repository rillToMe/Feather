import feather from "../src";
import os;
import std;

enum Handler {
    Home,
    ListUsers,
    CreateUser,
    GetUser,
    HeadHealth,
    OptionsUsers
}

enum Middleware {
    RequestLog
}

fn route_handler(
    handler:  Handler,
    request:  HttpRequest&,
    params:   const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    if handler == Handler.Home {
        set_header(response, "Content-Type", "text/plain");
        set_body(response, "Welcome to Feather");
        return HandlerResult.Ok;
    }
    if handler == Handler.ListUsers {
        set_header(response, "Content-Type", "application/json");
        set_body(response, "[{\"id\":1,\"name\":\"alice\"},{\"id\":2,\"name\":\"bob\"}]");
        return HandlerResult.Ok;
    }
    if handler == Handler.CreateUser {
        response.status = 201;
        set_header(response, "Content-Type", "text/plain");
        set_body(response, "created:");
        response.body.append(request.body);
        return HandlerResult.Ok;
    }
    if handler == Handler.GetUser {
        let id = get_route_param(params, "id");
        set_header(response, "Content-Type", "application/json");
        set_body(response, "{\"id\":\"");
        response.body.append(id);
        response.body.append("\"}");
        return HandlerResult.Ok;
    }
    if handler == Handler.HeadHealth {
        set_header(response, "Content-Type", "text/plain");
        set_body(response, "healthy");
        return HandlerResult.Ok;
    }
    if handler == Handler.OptionsUsers {
        response.status = 204;
        set_header(response, "Allow", "GET, HEAD, POST, OPTIONS");
        return HandlerResult.Ok;
    }
    return HandlerResult.Ok;
}

fn request_log_middleware(
    middleware: Middleware,
    phase:      MiddlewarePhase,
    request:    HttpRequest&,
    response:   HttpResponse&
) -> MiddlewareAction {
    if phase == MiddlewarePhase.Before {
        set_header(response, "X-Feather-Middleware", "request-log");
    } else {
        set_header(response, "X-Feather-After", "request-log");
    }
    return MiddlewareAction.Continue;
}

fn main() {
    var requested_port: i64 = 8080;
    if arg_count() > 1 {
        var port_text: u8[>..] = [];
        arg(1, port_text);
        let parsed, ok = parse_int(port_text);
        if !ok || parsed < 0 || parsed > 65535 {
            print("Usage: routed_server [port]");
            return;
        }
        requested_port = parsed;
    }

    var app: Router<Handler, Middleware> = new_router<Handler, Middleware>();
    assert(app.get("/", Handler.Home) == RouterError.Ok);
    assert(app.get("/users", Handler.ListUsers) == RouterError.Ok);
    assert(app.post("/users", Handler.CreateUser) == RouterError.Ok);
    assert(app.get("/users/:id", Handler.GetUser) == RouterError.Ok);
    assert(app.head("/health", Handler.HeadHealth) == RouterError.Ok);
    assert(app.options("/users", Handler.OptionsUsers) == RouterError.Ok);
    assert(app.use(Middleware.RequestLog) == RouterError.Ok);

    var error: i64 = 0;
    if !tcp_init(error) {
        print("Winsock initialization failed: ", error);
        return;
    }

    var listener:   u64 = 0;
    var bound_port: i32 = 0;
    if !tcp_listen(requested_port as i32, listener, bound_port, error) {
        print("Listen failed: ", error);
        tcp_cleanup(error);
        return;
    }

    print("Feather routed server listening on http://127.0.0.1:", bound_port);
    flush_stdout();

    while true {
        var connection_error: i64 = 0;
        if !serve_routed_once(
            listener,
            app,
            connection_error,
            route_handler,
            request_log_middleware
        ) {
            print("Accept failed: ", connection_error);
            break;
        }
        if connection_error != 0 {
            print("Connection error: ", connection_error);
        }
    }

    tcp_close(listener, error);
    tcp_cleanup(error);
}
