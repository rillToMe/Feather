import feather from "../src";
import os;
import std;

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("ServerConfig example");
}

fn HealthHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("ok");
}

fn main() {
    var requested_port: i64 = 8080;
    if arg_count() > 1 {
        var port_text: u8[>..] = [];
        arg(1, port_text);
        let parsed, ok = parse_int(port_text);
        if !ok || parsed < 0 || parsed > 65535 {
            print("Usage: server_config [port]\n");
            return;
        }
        requested_port = parsed;
    }

    var config = default_server_config();
    let bind_error = set_server_bind_address(config, "127.0.0.1");
    if bind_error != ServerConfigError.Ok {
        print("Invalid bind address: ", server_config_error_message(bind_error), "\n");
        return;
    }
    config.port = requested_port as i32;
    config.recv_timeout_ms = 3000;
    config.send_timeout_ms = 3000;
    config.request_timeout_ms = 5000;
    config.max_request_len = 512;
    config.max_response_len = 1024;

    let config_error = validate_server_config(config);
    if config_error != ServerConfigError.Ok {
        print("Invalid server configuration: ", server_config_error_message(config_error), "\n");
        return;
    }

    let app = feather::create();
    app.get("/", HomeHandler);
    app.get("/health", HealthHandler);

    print("server_config listening on http://", config.bind_address, ":", config.port, "\n");
    print("limits: max_request_len=", config.max_request_len, " max_response_len=", config.max_response_len, "\n");
    flush_stdout();

    var error: i64 = 0;
    app.listen_config(config, error);
    if error != 0 {
        print("Server failed: ", error, " - ", server_error_message(error), "\n");
    }
}
