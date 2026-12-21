import feather from "../src";
import std;

fn read_until_close(
    connection: u64,
    out:        u8[>..]&,
    out_error:  i64&,
) -> bool {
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

fn open_listener(out_port: i32&, out_error: i64&) -> u64 {
    var listener: u64 = 0;
    assert(tcp_listen(0, listener, out_port, out_error));
    assert(out_error == TCP_ERROR_NONE);
    assert(listener != 0);
    assert(out_port > 0);
    return listener;
}

fn test_init_and_cleanup() {
    var error: i64 = 0;
    for i in 5 {
        assert(tcp_init(error));
        assert(error == TCP_ERROR_NONE);
        assert(tcp_cleanup(error));
        assert(error == TCP_ERROR_NONE);
    }
}

fn test_shutdown_send() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    assert(!tcp_shutdown_send(0, error));
    assert(error == TCP_ERROR_INVALID_HANDLE);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    var server: u64 = 0;
    assert(tcp_accept(listener, server, error));

    assert(tcp_shutdown_send(server, error));
    assert(error == TCP_ERROR_NONE);

    var buffer: u8[..16] = [];
    buffer.resize(16, 0);
    let received = tcp_recv(client, buffer[0..16], error);
    assert(error == TCP_ERROR_NONE);
    assert(received == 0);

    assert(tcp_close(client, error));
    assert(tcp_close(server, error));
    assert(tcp_close(listener, error));
}

fn test_timeout_configuration_and_receive_timeout() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    assert(!tcp_set_timeouts(0, 100, 100, error));
    assert(error == TCP_ERROR_INVALID_HANDLE);
    assert(!tcp_set_timeouts(listener, -1, 100, error));
    assert(error == TCP_ERROR_INVALID_TIMEOUT);
    assert(!tcp_set_timeouts(listener, 100, -1, error));
    assert(error == TCP_ERROR_INVALID_TIMEOUT);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    var server: u64 = 0;
    assert(tcp_accept(listener, server, error));

    assert(tcp_set_timeouts(server, 100, 500, error));
    assert(error == TCP_ERROR_NONE);

    var buffer: u8[..16] = [];
    buffer.resize(16, 0);
    let received = tcp_recv(server, buffer[0..16], error);
    assert(received == -1);
    assert(error == TCP_ERROR_TIMEOUT);

    assert(tcp_close(client, error));
    assert(tcp_close(server, error));
    assert(tcp_close(listener, error));
}

fn test_receive_until_deadline() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var buffer: u8[..16] = [];
    buffer.resize(16, 0);

    let now1 = tcp_now_ms();
    let now2 = tcp_now_ms();
    assert(now2 >= now1);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    var server: u64 = 0;
    assert(tcp_accept(listener, server, error));

    assert(tcp_recv_until(0, buffer[0..16], tcp_now_ms() + 100, error) == -1);
    assert(error == TCP_ERROR_INVALID_HANDLE);
    assert(tcp_recv_until(server, buffer[0..0], tcp_now_ms() + 100, error) == -1);
    assert(error == TCP_ERROR_INVALID_ARGUMENT);

    let started = tcp_now_ms();
    let timed_out = tcp_recv_until(server, buffer[0..16], started + 60, error);
    let elapsed = tcp_now_ms() - started;
    assert(timed_out == -1);
    assert(error == TCP_ERROR_TIMEOUT);
    assert(elapsed >= 40);
    assert(elapsed < 1500);

    assert(tcp_send(client, "ping", error));
    let ready = tcp_recv_until(server, buffer[0..16], tcp_now_ms() + 500, error);
    assert(ready == 4);
    assert(error == TCP_ERROR_NONE);
    assert(buffer[0..4] == "ping");

    assert(tcp_send(client, "abcdefgh", error));
    let part = tcp_recv_until(server, buffer[0..3], tcp_now_ms() + 500, error);
    assert(part == 3);
    assert(error == TCP_ERROR_NONE);
    assert(buffer[0..3] == "abc");
    let rest = tcp_recv_until(server, buffer[0..16], tcp_now_ms() + 500, error);
    assert(rest == 5);
    assert(error == TCP_ERROR_NONE);
    assert(buffer[0..5] == "defgh");

    let expired = tcp_recv_until(server, buffer[0..16], tcp_now_ms() - 1, error);
    assert(expired == -1);
    assert(error == TCP_ERROR_TIMEOUT);

    assert(tcp_close(client, error));
    let closed = tcp_recv_until(server, buffer[0..16], tcp_now_ms() + 500, error);
    assert(closed == 0);
    assert(error == TCP_ERROR_NONE);

    assert(tcp_close(server, error));
    assert(tcp_close(listener, error));
}

fn test_invalid_ports() {
    var listener: u64 = 99;
    var port:     i32 = 99;
    var error:    i64 = 0;

    assert(!tcp_listen(-1, listener, port, error));
    assert(error == TCP_ERROR_INVALID_PORT);
    assert(listener == 0);
    assert(port == 0);

    assert(!tcp_listen(65536, listener, port, error));
    assert(error == TCP_ERROR_INVALID_PORT);
    assert(listener == 0);
    assert(port == 0);

    var connection: u64 = 0;
    assert(!tcp_connect(0, connection, error));
    assert(error == TCP_ERROR_INVALID_PORT);
    assert(connection == 0);

    assert(!tcp_connect(65536, connection, error));
    assert(error == TCP_ERROR_INVALID_PORT);
    assert(connection == 0);
}

fn test_bind_listen_and_bind_failure() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var second_listener: u64 = 99;
    var second_port:     i32 = 99;
    assert(!tcp_listen(port, second_listener, second_port, error));
    assert(error != TCP_ERROR_NONE);
    assert(second_listener == 0);
    assert(second_port == 0);

    assert(tcp_close(listener, error));
    assert(error == TCP_ERROR_NONE);
}

fn test_accept_receive_send_close() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(error == TCP_ERROR_NONE);
    assert(client != 0);

    var server: u64 = 0;
    assert(tcp_accept(listener, server, error));
    assert(error == TCP_ERROR_NONE);
    assert(server != 0);

    assert(tcp_send(client, "ping", error));
    assert(error == TCP_ERROR_NONE);

    var buffer: u8[..16] = [];
    buffer.resize(16, 0);
    let received = tcp_recv(server, buffer[0..16], error);
    assert(error == TCP_ERROR_NONE);
    assert(received == 4);
    assert(buffer[0..4] == "ping");

    assert(tcp_send(server, "pong", error));
    assert(error == TCP_ERROR_NONE);

    let received_reply = tcp_recv(client, buffer[0..16], error);
    assert(error == TCP_ERROR_NONE);
    assert(received_reply == 4);
    assert(buffer[0..4] == "pong");

    assert(tcp_close(client, error));
    assert(error == TCP_ERROR_NONE);
    assert(tcp_close(server, error));
    assert(error == TCP_ERROR_NONE);
    assert(tcp_close(listener, error));
    assert(error == TCP_ERROR_NONE);
}

fn test_large_send() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));

    var server: u64 = 0;
    assert(tcp_accept(listener, server, error));

    var payload: u8[>..] = [];
    for i in 4096 {
        payload.push((i % 251) as u8);
    }

    assert(tcp_send(client, payload, error));
    assert(error == TCP_ERROR_NONE);

    var received: u8[>..]    = [];
    var chunk:    u8[..1024] = [];
    chunk.resize(1024, 0);
    while received.len < payload.len {
        let n = tcp_recv(server, chunk[0..1024], error);
        assert(error == TCP_ERROR_NONE);
        assert(n > 0);
        received.append(chunk[0..n]);
    }

    assert(received.len == payload.len);
    assert(received == payload);

    assert(tcp_close(client, error));
    assert(tcp_close(server, error));
    assert(tcp_close(listener, error));
}

fn test_connection_close_and_client_disconnect() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));

    var server: u64 = 0;
    assert(tcp_accept(listener, server, error));

    assert(tcp_close(client, error));

    var buffer: u8[..16] = [];
    buffer.resize(16, 0);
    let received = tcp_recv(server, buffer[0..16], error);
    assert(error == TCP_ERROR_NONE);
    assert(received == 0);

    assert(tcp_close(server, error));
    assert(tcp_close(listener, error));

    var listener2 = open_listener(port, error);
    var client2: u64 = 0;
    assert(tcp_connect(port, client2, error));
    var server2: u64 = 0;
    assert(tcp_accept(listener2, server2, error));
    assert(tcp_close(server2, error));
    let closed = tcp_recv(client2, buffer[0..16], error);
    assert(error == TCP_ERROR_NONE);
    assert(closed == 0);

    assert(tcp_close(client2, error));
    assert(tcp_close(listener2, error));
}

fn test_server_hello_response() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(
        client,
        "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n",
        error,
    ));

    var server_error: i64 = 0;
    assert(serve_http_once(listener, server_error));
    assert(server_error == TCP_ERROR_NONE);

    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(response, "HTTP/1.1 200 OK\r\n"));
    assert(find(response, "Hello from Feather!") >= 0);

    assert(tcp_close(client, error));
    assert(tcp_close(listener, error));
}

fn test_server_malformed_request() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET / HTTP/1.1\r\nBrokenHeader\r\n\r\n", error));

    var server_error: i64 = 0;
    assert(serve_http_once(listener, server_error));
    assert(server_error == TCP_ERROR_NONE);

    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(response, "HTTP/1.1 400 Bad Request\r\n"));
    assert(find(response, "Bad Request") >= 0);

    assert(tcp_close(client, error));
    assert(tcp_close(listener, error));
}

fn test_server_oversized_request() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));

    var oversized: u8[>..] = [];
    oversized.append("GET / HTTP/1.1\r\nHost: localhost\r\nX-Fill: ");
    while oversized.len < MAX_HTTP_REQUEST_LEN {
        oversized.push(65);
    }
    assert(oversized.len == MAX_HTTP_REQUEST_LEN);
    assert(tcp_send(client, oversized, error));

    var server_error: i64 = 0;
    assert(serve_http_once(listener, server_error));
    assert(server_error == TCP_ERROR_NONE);

    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(response, "HTTP/1.1 413 "));

    assert(tcp_close(client, error));
    assert(tcp_close(listener, error));
}

fn test_server_oversized_body_declaration() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(
        client,
        "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 8193\r\n\r\n",
        error,
    ));

    var server_error: i64 = 0;
    assert(serve_http_once(listener, server_error));
    assert(server_error == TCP_ERROR_NONE);

    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(response, "HTTP/1.1 413 "));

    assert(tcp_close(client, error));
    assert(tcp_close(listener, error));
}

fn test_server_client_disconnect() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_close(client, error));

    var server_error: i64 = 0;
    assert(serve_http_once(listener, server_error));
    assert(server_error == TCP_ERROR_NONE);

    assert(tcp_close(listener, error));
}

fn test_server_client_disconnect_mid_request() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET / HTTP/1.1\r\nHost: local", error));
    assert(tcp_close(client, error));

    var server_error: i64 = 0;
    assert(serve_http_once(listener, server_error));
    assert(server_error == TCP_ERROR_NONE);

    assert(tcp_close(listener, error));
}

fn test_server_oversized_request_with_unread_data() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));

    var oversized: u8[>..] = [];
    oversized.append("GET / HTTP/1.1\r\nHost: localhost\r\nX-Fill: ");
    while oversized.len < MAX_HTTP_REQUEST_LEN + 4096 {
        oversized.push(65);
    }
    assert(oversized.len == MAX_HTTP_REQUEST_LEN + 4096);
    assert(tcp_send(client, oversized, error));

    var server_error: i64 = 0;
    assert(serve_http_once(listener, server_error));
    assert(server_error == TCP_ERROR_NONE);

    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(response, "HTTP/1.1 413 "));

    assert(tcp_close(client, error));
    assert(tcp_close(listener, error));
}

fn test_server_rapid_restart() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let first_listener = open_listener(port, error);

    var client1: u64 = 0;
    assert(tcp_connect(port, client1, error));
    assert(tcp_send(
        client1,
        "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n",
        error,
    ));

    var server_error: i64 = 0;
    assert(serve_http_once(first_listener, server_error));
    assert(server_error == TCP_ERROR_NONE);

    var response1: u8[>..] = [];
    assert(read_until_close(client1, response1, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(response1, "HTTP/1.1 200 OK\r\n"));

    assert(tcp_close(client1, error));
    assert(tcp_close(first_listener, error));

    var second_listener: u64 = 0;
    var second_port:     i32 = 0;
    assert(tcp_listen(port, second_listener, second_port, error));
    assert(error == TCP_ERROR_NONE);
    assert(second_port == port);

    var client2: u64 = 0;
    assert(tcp_connect(port, client2, error));
    assert(tcp_send(
        client2,
        "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n",
        error,
    ));
    assert(serve_http_once(second_listener, server_error));
    assert(server_error == TCP_ERROR_NONE);

    var response2: u8[>..] = [];
    assert(read_until_close(client2, response2, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(response2, "HTTP/1.1 200 OK\r\n"));

    assert(tcp_close(client2, error));
    assert(tcp_close(second_listener, error));
}

fn test_accept_failure() {
    var error: i64 = 0;
    var port:  i32 = 0;
    let listener = open_listener(port, error);
    assert(tcp_close(listener, error));

    var server_error: i64 = 0;
    assert(!serve_http_once(listener, server_error));
    assert(server_error != TCP_ERROR_NONE);
}

fn test_invalid_handles() {
    var error:  i64     = 0;
    var buffer: u8[..4] = [];
    buffer.resize(4, 0);

    assert(!tcp_close(0, error));
    assert(error == TCP_ERROR_INVALID_HANDLE);

    let received = tcp_recv(0, buffer[0..4], error);
    assert(received == -1);
    assert(error == TCP_ERROR_INVALID_HANDLE);

    assert(!tcp_send(0, "x", error));
    assert(error == TCP_ERROR_INVALID_HANDLE);
}

fn main() {
    test_init_and_cleanup();

    var error: i64 = 0;
    assert(tcp_init(error));
    assert(error == TCP_ERROR_NONE);

    test_invalid_ports();
    test_shutdown_send();
    test_timeout_configuration_and_receive_timeout();
    test_receive_until_deadline();
    test_bind_listen_and_bind_failure();
    test_accept_receive_send_close();
    test_large_send();
    test_connection_close_and_client_disconnect();
    test_server_hello_response();
    test_server_malformed_request();
    test_server_oversized_request();
    test_server_oversized_body_declaration();
    test_server_oversized_request_with_unread_data();
    test_server_client_disconnect();
    test_server_client_disconnect_mid_request();
    test_server_rapid_restart();
    test_accept_failure();
    test_invalid_handles();

    assert(tcp_cleanup(error));
    assert(error == TCP_ERROR_NONE);
    print("All TCP transport tests passed");
}
