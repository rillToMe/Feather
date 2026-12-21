import feather from "../src";
import os;
import std;

fn main() {
    var requested_port: i64 = 8080;
    if arg_count() > 1 {
        var port_text: u8[>..] = [];
        arg(1, port_text);
        let parsed, ok = parse_int(port_text);
        if !ok || parsed < 0 || parsed > 65535 {
            print("Usage: tcp_hello_server [port]");
            return;
        }
        requested_port = parsed;
    }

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

    print("Feather listening on http://127.0.0.1:", bound_port);
    flush_stdout();

    while true {
        var connection_error: i64 = 0;
        if !serve_http_once(listener, connection_error) {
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
