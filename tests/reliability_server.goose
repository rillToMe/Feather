import feather from "../src";
import os;
import std;

enum ReliabilityHandler {
    Ok,
    Exact,
    Big,
    Bad
}

enum ReliabilityMiddleware {
    Noop
}

fn reliability_middleware(
    middleware: ReliabilityMiddleware,
    phase:      MiddlewarePhase,
    request:    HttpRequest&,
    response:   HttpResponse&
) -> MiddlewareAction {
    return MiddlewareAction.Continue;
}

fn reliability_handler(
    handler:  ReliabilityHandler,
    request:  HttpRequest&,
    params:   const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    if handler == ReliabilityHandler.Exact {
        var body: u8[..256] = [];
        for i in 141 {
            body.push(69);
        }
        set_body(response, body);
        return HandlerResult.Ok;
    }
    if handler == ReliabilityHandler.Big {
        var body: u8[..256] = [];
        for i in 256 {
            body.push(65);
        }
        set_body(response, body);
        return HandlerResult.Ok;
    }
    if handler == ReliabilityHandler.Bad {
        response.headers.push(HttpHeader {
            name: str("Bad Name"),
            value: str("value")
        });
        set_body(response, "bad");
        return HandlerResult.Ok;
    }
    set_body(response, "ok");
    return HandlerResult.Ok;
}

fn main() {
    var requested_port: i64 = 18083;
    if arg_count() > 1 {
        var port_text: u8[>..] = [];
        arg(1, port_text);
        let parsed, ok = parse_int(port_text);
        if !ok || parsed < 0 || parsed > 65535 {
            print("Usage: reliability_server [port]");
            return;
        }
        requested_port = parsed;
    }

    var app: Router<ReliabilityHandler, ReliabilityMiddleware> = new_router<ReliabilityHandler, ReliabilityMiddleware>();
    assert(app.get("/ok", ReliabilityHandler.Ok) == RouterError.Ok);
    assert(app.get("/exact", ReliabilityHandler.Exact) == RouterError.Ok);
    assert(app.get("/big", ReliabilityHandler.Big) == RouterError.Ok);
    assert(app.get("/bad", ReliabilityHandler.Bad) == RouterError.Ok);

    var config = default_server_config();
    config.port = requested_port as i32;
    config.request_timeout_ms = 500;
    config.recv_timeout_ms = 2500;
    config.send_timeout_ms = 1000;
    config.max_request_len = 512;
    config.max_response_len = 200;
    let config_error = validate_server_config(config);
    if config_error != ServerConfigError.Ok {
        print("Invalid reliability server config: ", server_config_error_code(config_error));
        return;
    }

    var error: i64 = 0;
    if !tcp_init(error) {
        print("Winsock initialization failed: ", error);
        return;
    }

    var listener: u64 = 0;
    var bound_port: i32 = 0;
    if !tcp_listen_ipv4(0x7F000001, config.port, listener, bound_port, error) {
        print("Listen failed: ", error);
        tcp_cleanup(error);
        return;
    }
    print("RELIABILITY_SERVER_READY");
    flush_stdout();

    while true {
        var connection_error: i64 = 0;
        if !serve_routed_once_config(
            listener,
            app,
            config,
            connection_error,
            reliability_handler,
            reliability_middleware
        ) {
            break;
        }
    }

    tcp_close(listener, error);
    tcp_cleanup(error);
}
