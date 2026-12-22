import feather from "../../../src";
import event_loop from "..";
import os;
import std;

fn new_summary() -> EventLoopSummary {
    return EventLoopSummary {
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
}

fn test_config_validation() {
    var config = default_event_loop_config(2);
    assert(validate_event_loop_config(config) == 0);

    config.capacity = 0;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_CAPACITY);
    config.capacity = EVENT_MAX_CONNECTIONS + 1;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_CAPACITY);

    config = default_event_loop_config(2);
    config.max_request_len = 0;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_REQUEST_LIMIT);
    config.max_request_len = MAX_HTTP_REQUEST_LEN + 1;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_REQUEST_LIMIT);

    config = default_event_loop_config(2);
    config.max_response_len = 0;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_RESPONSE_LIMIT);
    config.max_response_len = MAX_HTTP_RESPONSE_LEN + 1;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_RESPONSE_LIMIT);

    config = default_event_loop_config(2);
    config.request_timeout_ms = -1;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_REQUEST_TIMEOUT);

    config = default_event_loop_config(2);
    config.response_timeout_ms = -1;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_RESPONSE_TIMEOUT);

    config = default_event_loop_config(2);
    config.poll_interval_ms = 0;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_POLL_INTERVAL);
    config.poll_interval_ms = 1001;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_POLL_INTERVAL);

    config = default_event_loop_config(2);
    assert(config.test_send_buffer_bytes == 0);
    config.test_send_buffer_bytes = -1;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_SEND_BUFFER);
    config.test_send_buffer_bytes = EVENT_MAX_SEND_BUFFER_BYTES + 1;
    assert(validate_event_loop_config(config) == EVENT_CONFIG_ERROR_INVALID_SEND_BUFFER);
    config.test_send_buffer_bytes = 512;
    assert(validate_event_loop_config(config) == 0);
}

fn read_until_close(connection: u64, out: u8[>..]&, out_error: i64&) -> bool {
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

fn test_single_fast_request() {
    var error: i64 = 0;
    assert(event_init(error));
    assert(error == 0);
    var listener: u64 = 0;
    var port: i32 = 0;
    assert(event_listen(0, listener, port, error));
    assert(error == 0 && listener != 0 && port > 0);

    var config = default_event_loop_config(2);
    config.request_timeout_ms = 1000;
    config.response_timeout_ms = 1000;

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET /fast HTTP/1.1\r\nHost: localhost\r\n\r\n", error));

    fn respond(request: HttpRequest&, response: HttpResponse&) -> bool {
        set_body(response, "unit-ok");
        return true;
    }
    var summary = new_summary();
    var loop_error: i64 = 0;
    assert(run_event_loop(listener, config, 1, 0, summary, loop_error, respond));
    assert(loop_error == 0);
    assert(summary.accepted_connections == 1);
    assert(summary.closed_connections == 1);
    assert(summary.completed_requests == 1);
    assert(summary.rejected_connections == 0);
    assert(summary.request_deadline_closes == 0);

    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(error == 0);
    assert(starts_with(response, "HTTP/1.1 200 OK\r\n"));
    assert(find(response, "unit-ok") >= 0);
    assert(tcp_close(client, error));
    assert(event_cleanup(error));
}

fn test_malformed_request_response() {
    var error: i64 = 0;
    assert(event_init(error));
    var listener: u64 = 0;
    var port: i32 = 0;
    assert(event_listen(0, listener, port, error));
    var config = default_event_loop_config(2);
    config.request_timeout_ms = 1000;
    config.response_timeout_ms = 1000;

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET / HTTP/1.1\r\nBrokenHeader\r\n\r\n", error));

    fn respond(request: HttpRequest&, response: HttpResponse&) -> bool {
        set_body(response, "should-not-run");
        return true;
    }
    var summary = new_summary();
    var loop_error: i64 = 0;
    assert(run_event_loop(listener, config, 1, 0, summary, loop_error, respond));
    assert(summary.parse_error_responses == 1);
    assert(summary.completed_requests == 1);
    assert(summary.closed_connections == 1);

    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(starts_with(response, "HTTP/1.1 400 Bad Request\r\n"));
    assert(find(response, "should-not-run") < 0);
    assert(tcp_close(client, error));
    assert(event_cleanup(error));
}

fn test_idle_request_deadline() {
    var error: i64 = 0;
    assert(event_init(error));
    var listener: u64 = 0;
    var port: i32 = 0;
    assert(event_listen(0, listener, port, error));
    var config = default_event_loop_config(2);
    config.request_timeout_ms = 80;
    config.response_timeout_ms = 1000;
    config.poll_interval_ms = 10;

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));

    fn respond(request: HttpRequest&, response: HttpResponse&) -> bool {
        set_body(response, "unreachable");
        return true;
    }
    var summary = new_summary();
    var loop_error: i64 = 0;
    assert(run_event_loop(listener, config, 0, 250, summary, loop_error, respond));
    assert(summary.accepted_connections == 1);
    assert(summary.request_deadline_closes == 1);
    assert(summary.completed_requests == 0);
    assert(summary.closed_connections == 1);

    var buffer: u8[..16] = [];
    buffer.resize(16, 0);
    let received = tcp_recv(client, buffer[0..16], error);
    assert(received == 0);
    assert(error == 0);
    assert(tcp_close(client, error));
    assert(event_cleanup(error));
}

fn test_capacity_overflow() {
    var error: i64 = 0;
    assert(event_init(error));
    var listener: u64 = 0;
    var port: i32 = 0;
    assert(event_listen(0, listener, port, error));
    var config = default_event_loop_config(2);
    config.request_timeout_ms = 1000;
    config.response_timeout_ms = 1000;
    config.poll_interval_ms = 10;

    var clients: u64[3] = [0; 3];
    for i in 3 {
        assert(tcp_connect(port, clients[i], error));
        assert(error == 0);
    }

    fn respond(request: HttpRequest&, response: HttpResponse&) -> bool {
        set_body(response, "unused");
        return true;
    }
    var summary = new_summary();
    var loop_error: i64 = 0;
    assert(run_event_loop(listener, config, 0, 120, summary, loop_error, respond));
    assert(summary.accepted_connections == 3);
    assert(summary.rejected_connections == 1);
    assert(summary.closed_connections == 3);
    assert(summary.completed_requests == 0);

    var buffer: u8[..16] = [];
    buffer.resize(16, 0);
    for i in 3 {
        let received = tcp_recv(clients[i], buffer[0..16], error);
        assert(received == 0);
        assert(tcp_close(clients[i], error));
    }
    assert(event_cleanup(error));
}

fn test_handler_failure_response() {
    var error: i64 = 0;
    assert(event_init(error));
    var listener: u64 = 0;
    var port: i32 = 0;
    assert(event_listen(0, listener, port, error));
    var config = default_event_loop_config(2);
    config.request_timeout_ms = 1000;
    config.response_timeout_ms = 1000;

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET /fail HTTP/1.1\r\nHost: localhost\r\n\r\n", error));

    fn respond(request: HttpRequest&, response: HttpResponse&) -> bool {
        set_body(response, "ignored");
        return false;
    }
    var summary = new_summary();
    var loop_error: i64 = 0;
    assert(run_event_loop(listener, config, 1, 0, summary, loop_error, respond));
    assert(summary.handler_failures == 1);
    assert(summary.completed_requests == 1);
    assert(summary.closed_connections == 1);

    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(starts_with(response, "HTTP/1.1 500 Internal Server Error\r\n"));
    assert(find(response, "ignored") < 0);
    assert(tcp_close(client, error));
    assert(event_cleanup(error));
}

fn test_serialization_failure_closes_connection() {
    var error: i64 = 0;
    assert(event_init(error));
    var listener: u64 = 0;
    var port: i32 = 0;
    assert(event_listen(0, listener, port, error));
    var config = default_event_loop_config(2);
    config.max_response_len = 32;
    config.request_timeout_ms = 1000;
    config.response_timeout_ms = 1000;
    config.poll_interval_ms = 10;

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", error));

    fn respond(request: HttpRequest&, response: HttpResponse&) -> bool {
        set_body(response, "this response cannot fit in thirty-two bytes");
        return true;
    }
    var summary = new_summary();
    var loop_error: i64 = 0;
    assert(run_event_loop(listener, config, 0, 120, summary, loop_error, respond));
    assert(summary.serialization_failures == 1);
    assert(summary.completed_requests == 0);
    assert(summary.closed_connections == 1);

    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(response.len == 0);
    assert(tcp_close(client, error));
    assert(event_cleanup(error));
}

fn test_request_too_large_response() {
    var error: i64 = 0;
    assert(event_init(error));
    var listener: u64 = 0;
    var port: i32 = 0;
    assert(event_listen(0, listener, port, error));
    var config = default_event_loop_config(2);
    config.max_request_len = 64;
    config.request_timeout_ms = 1000;
    config.response_timeout_ms = 1000;

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    var payload: u8[>..] = [];
    payload.append("GET / HTTP/1.1\r\nHost: localhost\r\nX-Fill: ");
    for i in 23 {
        payload.push(65);
    }
    assert(payload.len == 64);
    assert(tcp_send(client, payload, error));

    fn respond(request: HttpRequest&, response: HttpResponse&) -> bool {
        set_body(response, "should-not-run");
        return true;
    }
    var summary = new_summary();
    var loop_error: i64 = 0;
    assert(run_event_loop(listener, config, 1, 0, summary, loop_error, respond));
    assert(summary.parse_error_responses == 1);
    assert(summary.completed_requests == 1);
    assert(summary.closed_connections == 1);

    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(starts_with(response, "HTTP/1.1 413 Content Too Large\r\n"));
    assert(find(response, "should-not-run") < 0);
    assert(tcp_close(client, error));
    assert(event_cleanup(error));
}

fn test_response_deadline_sweep() {
    var slots: ConnectionSlot[EVENT_MAX_CONNECTIONS] = [new_connection_slot(); EVENT_MAX_CONNECTIONS];
    slots[2].state = ConnectionState.WritingResponse;
    slots[2].response_len = 100;
    slots[2].response_deadline_ms = 50;

    var summary = new_summary();
    sweep_event_deadlines(slots, 4, summary, 49);
    assert(summary.response_deadline_closes == 0);
    assert(slots[2].state == ConnectionState.WritingResponse);

    sweep_event_deadlines(slots, 4, summary, 50);
    assert(summary.response_deadline_closes == 1);
    assert(summary.closed_connections == 1);
    assert(summary.close_errors == 0);
    assert(slots[2].state == ConnectionState.Free);
    assert(slots[2].response_len == 0);
}

fn main() {
    test_config_validation();
    test_single_fast_request();
    test_malformed_request_response();
    test_handler_failure_response();
    test_serialization_failure_closes_connection();
    test_request_too_large_response();
    test_idle_request_deadline();
    test_capacity_overflow();
    test_response_deadline_sweep();
    print("All event loop Goose tests passed\n");
}
