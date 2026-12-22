import feather from "../../src";
import os;
import std;

fn main() {
    var port: i64 = 18202;
    if arg_count() > 1 {
        var text: u8[>..] = [];
        arg(1, text);
        let parsed, ok = parse_int(text);
        if !ok || parsed < 0 || parsed > 65535 {
            print("usage: goose_baseline [port]\n");
            return;
        }
        port = parsed;
    }

    var error: i64 = 0;
    if !tcp_init(error) {
        print("tcp_init failed: ", error, "\n");
        return;
    }
    var listener: u64 = 0;
    var bound_port: i32 = 0;
    if !tcp_listen_ipv4(0x7F000001, port as i32, listener, bound_port, error) {
        print("listen failed: ", error, "\n");
        tcp_cleanup(error);
        return;
    }
    print("GOOSE_BASELINE_READY port=", bound_port, "\n");
    flush_stdout();

    var input: u8[..8192] = [];
    input.resize(8192, 0);
    let response = "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 2\r\n\r\nok";

    while true {
        var connection: u64 = 0;
        if !tcp_accept(listener, connection, error) {
            break;
        }
        var timeout_error: i64 = 0;
        if tcp_set_timeouts(connection, 5000, 5000, timeout_error) {
            var header_done = false;
            for attempt in 16 {
                if header_done { break; }
                var recv_error: i64 = 0;
                let n = tcp_recv(connection, input[0..8192], recv_error);
                if n <= 0 { break; }
                if n >= 4 {
                    for i in n - 3 {
                        if input[i] == 13 && input[i + 1] == 10 &&
                           input[i + 2] == 13 && input[i + 3] == 10 {
                            header_done = true;
                            break;
                        }
                    }
                }
            }
            if header_done {
                var send_error: i64 = 0;
                tcp_send(connection, response, send_error);
            }
        }
        var close_error: i64 = 0;
        tcp_close(connection, close_error);
    }

    tcp_close(listener, error);
    tcp_cleanup(error);
}
