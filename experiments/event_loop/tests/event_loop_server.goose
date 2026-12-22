import feather from "../../../src";
import event_loop from "..";
import os;
import std;

fn main() {
    var requested_port: i64 = 18084;
    var capacity: i64 = 64;
    var request_timeout_ms: i64 = 5000;
    var response_timeout_ms: i64 = 5000;
    var poll_interval_ms: i64 = 25;
    var max_request_len: i64 = MAX_HTTP_REQUEST_LEN;
    var max_response_len: i64 = MAX_HTTP_RESPONSE_LEN;
    var max_requests: i64 = 0;
    var max_runtime_ms: i64 = 0;
    var slow_ms: i64 = 0;
    var test_send_buffer_bytes: i64 = 0;
    var bind_address: u32 = 0;
    var has_bind_ip = false;

    var i: i64 = 1;
    while i < arg_count() {
        var token: u8[>..] = [];
        arg(i, token);
        var value: u8[>..] = [];
        var has_value = false;
        if i + 1 < arg_count() {
            arg(i + 1, value);
            has_value = true;
        }
        if token == "--port" && has_value {
            let parsed, ok = parse_int(value);
            if !ok || parsed < 0 || parsed > 65535 {
                print("Invalid --port\n");
                return;
            }
            requested_port = parsed;
            i += 1;
        } else if token == "--capacity" && has_value {
            let parsed, ok = parse_int(value);
            if !ok {
                print("Invalid --capacity\n");
                return;
            }
            capacity = parsed;
            i += 1;
        } else if token == "--request-timeout" && has_value {
            let parsed, ok = parse_int(value);
            if !ok {
                print("Invalid --request-timeout\n");
                return;
            }
            request_timeout_ms = parsed;
            i += 1;
        } else if token == "--response-timeout" && has_value {
            let parsed, ok = parse_int(value);
            if !ok {
                print("Invalid --response-timeout\n");
                return;
            }
            response_timeout_ms = parsed;
            i += 1;
        } else if token == "--poll-interval" && has_value {
            let parsed, ok = parse_int(value);
            if !ok {
                print("Invalid --poll-interval\n");
                return;
            }
            poll_interval_ms = parsed;
            i += 1;
        } else if token == "--max-request-len" && has_value {
            let parsed, ok = parse_int(value);
            if !ok {
                print("Invalid --max-request-len\n");
                return;
            }
            max_request_len = parsed;
            i += 1;
        } else if token == "--max-response-len" && has_value {
            let parsed, ok = parse_int(value);
            if !ok {
                print("Invalid --max-response-len\n");
                return;
            }
            max_response_len = parsed;
            i += 1;
        } else if token == "--max-requests" && has_value {
            let parsed, ok = parse_int(value);
            if !ok {
                print("Invalid --max-requests\n");
                return;
            }
            max_requests = parsed;
            i += 1;
        } else if token == "--max-runtime" && has_value {
            let parsed, ok = parse_int(value);
            if !ok {
                print("Invalid --max-runtime\n");
                return;
            }
            max_runtime_ms = parsed;
            i += 1;
        } else if token == "--slow-ms" && has_value {
            let parsed, ok = parse_int(value);
            if !ok || parsed < 0 {
                print("Invalid --slow-ms\n");
                return;
            }
            slow_ms = parsed;
            i += 1;
        } else if token == "--test-send-buffer-bytes" && has_value {
            let parsed, ok = parse_int(value);
            if !ok {
                print("Invalid --test-send-buffer-bytes\n");
                return;
            }
            test_send_buffer_bytes = parsed;
            i += 1;
        } else if token == "--bind-ip" && has_value {
            if !parse_ipv4_address(value, bind_address) {
                print("Invalid --bind-ip\n");
                return;
            }
            has_bind_ip = true;
            i += 1;
        } else {
            print("Unknown argument: ", token, "\n");
            print("Usage: event_loop_server [--port N] [--capacity N] [--request-timeout MS] [--response-timeout MS] [--poll-interval MS] [--max-request-len N] [--max-response-len N] [--max-requests N] [--max-runtime MS] [--slow-ms MS] [--test-send-buffer-bytes N] [--bind-ip A.B.C.D]\n");
            return;
        }
        i += 1;
    }

    var config = default_event_loop_config(capacity);
    config.max_request_len = max_request_len;
    config.max_response_len = max_response_len;
    config.request_timeout_ms = request_timeout_ms;
    config.response_timeout_ms = response_timeout_ms;
    config.poll_interval_ms = poll_interval_ms;
    config.test_send_buffer_bytes = test_send_buffer_bytes;
    let config_error = validate_event_loop_config(config);
    if config_error != 0 {
        print("Invalid event loop config: ", config_error, "\n");
        return;
    }

    var error: i64 = 0;
    if !event_init(error) {
        print("Winsock initialization failed: ", error, "\n");
        return;
    }

    var listener: u64 = 0;
    var bound_port: i32 = 0;
    var listen_ok = false;
    if has_bind_ip {
        listen_ok = event_listen_ipv4(
            bind_address,
            requested_port as i32,
            listener,
            bound_port,
            error,
        );
    } else {
        listen_ok = event_listen(requested_port as i32, listener, bound_port, error);
    }
    if !listen_ok {
        print("Listen failed: ", error, "\n");
        var cleanup_error: i64 = 0;
        event_cleanup(cleanup_error);
        return;
    }

    print("EVENT_SERVER_READY port=", bound_port, " capacity=", capacity, "\n");
    flush_stdout();

    fn respond(request: HttpRequest&, response: HttpResponse&) -> bool {
        if request.target == "/slow" {
            print("SLOW_HANDLER_START\n");
            flush_stdout();
            sleep_ms(slow_ms);
            print("SLOW_HANDLER_END\n");
            flush_stdout();
            set_body(response, "slow");
            return true;
        }
        if request.target == "/big" {
            var body: u8[..MAX_HTTP_BODY_LEN] = [];
            for j in 8000 {
                body.push(66);
            }
            set_body(response, body);
            return true;
        }
        if request.target == "/fail" {
            return false;
        }
        set_body(response, "Hello from Feather!");
        return true;
    }

    var summary: EventLoopSummary = EventLoopSummary {
        accepted_connections: 0,
        rejected_connections: 0,
        closed_connections: 0,
        completed_requests: 0,
        parse_error_responses: 0,
        handler_failures: 0,
        serialization_failures: 0,
        request_deadline_closes: 0,
        response_deadline_closes: 0,
        receive_errors: 0,
        send_errors: 0,
        partial_response_sends: 0,
        send_blocked_events: 0,
        peer_disconnects: 0,
        accept_errors: 0,
        poll_errors: 0,
        close_errors: 0,
        ticks: 0
    };
    var loop_error: i64 = 0;
    let ok = run_event_loop(
        listener,
        config,
        max_requests,
        max_runtime_ms,
        summary,
        loop_error,
        respond,
    );

    print(
        "EVENT_SERVER_SUMMARY ok=", ok,
        " error=", loop_error,
        " accepted_connections=", summary.accepted_connections,
        " rejected_connections=", summary.rejected_connections,
        " closed_connections=", summary.closed_connections,
        " completed_requests=", summary.completed_requests,
        " parse_error_responses=", summary.parse_error_responses,
        " handler_failures=", summary.handler_failures,
        " serialization_failures=", summary.serialization_failures,
        " request_deadline_closes=", summary.request_deadline_closes,
        " response_deadline_closes=", summary.response_deadline_closes,
        " receive_errors=", summary.receive_errors,
        " send_errors=", summary.send_errors,
        " partial_response_sends=", summary.partial_response_sends,
        " send_blocked_events=", summary.send_blocked_events,
        " peer_disconnects=", summary.peer_disconnects,
        " accept_errors=", summary.accept_errors,
        " poll_errors=", summary.poll_errors,
        " close_errors=", summary.close_errors,
        " ticks=", summary.ticks,
        "\n",
    );
    flush_stdout();

    var cleanup_error: i64 = 0;
    event_cleanup(cleanup_error);
}
