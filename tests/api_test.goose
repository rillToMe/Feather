import feather from "../src";
import std;

enum ApiHandler {
    Ok,
    Big,
    BadHeader
}

enum ApiMiddleware {
    Noop
}

fn api_handler(
    handler:  ApiHandler,
    request:  HttpRequest&,
    params:   const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    if handler == ApiHandler.Big {
        set_body(response, "0123456789");
        return HandlerResult.Ok;
    }
    if handler == ApiHandler.BadHeader {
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

fn api_middleware(
    middleware: ApiMiddleware,
    phase:      MiddlewarePhase,
    request:    HttpRequest&,
    response:   HttpResponse&
) -> MiddlewareAction {
    return MiddlewareAction.Continue;
}

fn test_checked_serialization_errors() {
    var request = HttpRequest {
        method: HttpMethod.Get,
        target: "/",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };
    add_header(request.headers, "Host", "localhost");

    var out: u8[..256] = [];
    assert(serialize_request_checked(request, out) == SerializeError.Ok);

    var small: u8[..8] = [];
    assert(serialize_request_checked(request, small) == SerializeError.BufferTooSmall);
    assert(small.len == 0);

    request.headers.push(HttpHeader {
        name: str("Bad Name"),
        value: str("value")
    });
    var invalid: u8[..256] = [];
    assert(serialize_request_checked(request, invalid) == SerializeError.InvalidHeader);
    assert(invalid.len == 0);

    var response = new_response(200);
    set_header(response, "Content-Type", "text/plain");
    set_body(response, "hello");
    var response_out: u8[..256] = [];
    assert(serialize_response_checked(response, response_out) == SerializeError.Ok);
    assert(serialize_response_checked(response, HttpMethod.Head, HttpVersion.Http10, response_out) == SerializeError.Ok);

    var short_response: u8[..16] = [];
    assert(serialize_response_checked(response, short_response) == SerializeError.BufferTooSmall);

    var invalid_response = new_response(200);
    invalid_response.headers.push(HttpHeader {
        name: str("Bad Name"),
        value: str("value")
    });
    var invalid_out: u8[..256] = [];
    assert(serialize_response_checked(invalid_response, invalid_out) == SerializeError.InvalidHeader);
}

fn test_server_config_defaults_and_validation() {
    var config = default_server_config();
    assert(config.bind_address == "127.0.0.1");
    assert(config.port == 8080);
    assert(config.recv_timeout_ms == SERVER_RECV_TIMEOUT_MS);
    assert(config.send_timeout_ms == SERVER_SEND_TIMEOUT_MS);
    assert(config.request_timeout_ms == SERVER_REQUEST_TIMEOUT_MS);
    assert(config.max_request_len == MAX_HTTP_REQUEST_LEN);
    assert(config.max_response_len == MAX_HTTP_RESPONSE_LEN);
    assert(validate_server_config(config) == ServerConfigError.Ok);

    assert(set_server_bind_address(config, "0.0.0.0") == ServerConfigError.Ok);
    assert(validate_server_config(config) == ServerConfigError.Ok);
    assert(set_server_bind_address(config, "255.255.255.255") == ServerConfigError.Ok);
    assert(validate_server_config(config) == ServerConfigError.Ok);
    assert(set_server_bind_address(config, "256.0.0.1") == ServerConfigError.InvalidBindAddress);
    assert(config.bind_address == "255.255.255.255");
    assert(set_server_bind_address(config, "127.0.0") == ServerConfigError.InvalidBindAddress);
    assert(set_server_bind_address(config, "01.2.3.4") == ServerConfigError.InvalidBindAddress);
    assert(set_server_bind_address(config, "localhost") == ServerConfigError.InvalidBindAddress);
    assert(set_server_bind_address(config, "127.0.0.1 ") == ServerConfigError.InvalidBindAddress);
    assert(config.bind_address == "255.255.255.255");
    config.bind_address.clear();
    config.bind_address.append("256.0.0.1");
    assert(validate_server_config(config) == ServerConfigError.InvalidBindAddress);
    config = default_server_config();
    config.bind_address.clear();
    config.bind_address.append("localhost");
    assert(validate_server_config(config) == ServerConfigError.InvalidBindAddress);

    config = default_server_config();
    config.port = -1;
    assert(validate_server_config(config) == ServerConfigError.InvalidPort);
    config.port = 65536;
    assert(validate_server_config(config) == ServerConfigError.InvalidPort);
    config.port = 0;
    assert(validate_server_config(config) == ServerConfigError.Ok);

    config = default_server_config();
    config.recv_timeout_ms = -1;
    assert(validate_server_config(config) == ServerConfigError.InvalidTimeout);
    config = default_server_config();
    config.send_timeout_ms = -1;
    assert(validate_server_config(config) == ServerConfigError.InvalidTimeout);
    config = default_server_config();
    config.recv_timeout_ms = 0;
    config.send_timeout_ms = 0;
    assert(validate_server_config(config) == ServerConfigError.Ok);

    config = default_server_config();
    config.request_timeout_ms = -1;
    assert(validate_server_config(config) == ServerConfigError.InvalidRequestTimeout);
    config.request_timeout_ms = 0;
    assert(validate_server_config(config) == ServerConfigError.Ok);

    config = default_server_config();
    config.max_request_len = 0;
    assert(validate_server_config(config) == ServerConfigError.InvalidRequestLimit);
    config.max_request_len = MAX_HTTP_REQUEST_LEN + 1;
    assert(validate_server_config(config) == ServerConfigError.InvalidRequestLimit);
    config.max_request_len = 1;
    assert(validate_server_config(config) == ServerConfigError.Ok);

    config = default_server_config();
    config.max_response_len = 0;
    assert(validate_server_config(config) == ServerConfigError.InvalidResponseLimit);
    config.max_response_len = MAX_HTTP_RESPONSE_LEN + 1;
    assert(validate_server_config(config) == ServerConfigError.InvalidResponseLimit);
    config.max_response_len = 1;
    assert(validate_server_config(config) == ServerConfigError.Ok);

    var helper_config = default_server_config();
    assert(set_server_bind_address(helper_config, "0.0.0.0") == ServerConfigError.Ok);
    assert(helper_config.bind_address == "0.0.0.0");
    assert(set_server_bind_address(helper_config, "localhost") == ServerConfigError.InvalidBindAddress);
    assert(helper_config.bind_address == "0.0.0.0");
    assert(set_server_bind_address(helper_config, "1234.0.0.1") == ServerConfigError.InvalidBindAddress);
    assert(helper_config.bind_address == "0.0.0.0");
    assert(set_server_bind_address(helper_config, "255.255.255.255") == ServerConfigError.Ok);
    assert(helper_config.bind_address == "255.255.255.255");

    assert(server_config_error_message(ServerConfigError.Ok) == "configuration is valid");
    assert(server_config_error_message(ServerConfigError.InvalidBindAddress) == "bind_address must be a canonical numeric IPv4 address such as 127.0.0.1");
    assert(server_config_error_message(ServerConfigError.InvalidPort) == "port must be between 0 and 65535");
    assert(server_config_error_message(ServerConfigError.InvalidTimeout) == "recv_timeout_ms and send_timeout_ms must be non-negative");
    assert(server_config_error_message(ServerConfigError.InvalidRequestTimeout) == "request_timeout_ms must be non-negative");
    assert(server_config_error_message(ServerConfigError.InvalidRequestLimit) == "max_request_len must be between 1 and MAX_HTTP_REQUEST_LEN");
    assert(server_config_error_message(ServerConfigError.InvalidResponseLimit) == "max_response_len must be between 1 and MAX_HTTP_RESPONSE_LEN");

    assert(server_error_message(0) == "ok");
    assert(server_error_message(SERVER_ERROR_RESPONSE_TOO_LARGE) == "response exceeds ServerConfig.max_response_len");
    assert(server_error_message(SERVER_ERROR_RESPONSE_INVALID) == "response contains an invalid header");
    assert(server_error_message(SERVER_ERROR_INVALID_BIND_ADDRESS) == "bind_address must be a canonical numeric IPv4 address such as 127.0.0.1");
    assert(server_error_message(SERVER_ERROR_INVALID_PORT) == "port must be between 0 and 65535");
    assert(server_error_message(SERVER_ERROR_INVALID_TIMEOUT) == "recv_timeout_ms and send_timeout_ms must be non-negative");
    assert(server_error_message(SERVER_ERROR_INVALID_REQUEST_LIMIT) == "max_request_len must be between 1 and MAX_HTTP_REQUEST_LEN");
    assert(server_error_message(SERVER_ERROR_INVALID_RESPONSE_LIMIT) == "max_response_len must be between 1 and MAX_HTTP_RESPONSE_LEN");
    assert(server_error_message(SERVER_ERROR_INVALID_REQUEST_TIMEOUT) == "request_timeout_ms must be non-negative");
    assert(server_error_message(TCP_ERROR_TIMEOUT) == "request or socket operation timed out");
    assert(server_error_message(TCP_ERROR_INVALID_PORT) == "invalid port (must be 0..65535)");
}

fn test_listen_config_validation() {
    var app: Router<ApiHandler, ApiMiddleware> = new_router<ApiHandler, ApiMiddleware>();
    assert(app.get("/", ApiHandler.Ok) == RouterError.Ok);

    var config = default_server_config();
    config.bind_address.clear();
    config.bind_address.append("localhost");
    var error: i64 = 0;
    assert(!app.listen_config(config, error, api_handler, api_middleware));
    assert(error == SERVER_ERROR_INVALID_BIND_ADDRESS);

    config = default_server_config();
    config.port = 70000;
    assert(!app.listen_config(config, error, api_handler, api_middleware));
    assert(error == SERVER_ERROR_INVALID_PORT);

    config = default_server_config();
    config.recv_timeout_ms = -1;
    assert(!app.listen_config(config, error, api_handler, api_middleware));
    assert(error == SERVER_ERROR_INVALID_TIMEOUT);

    config = default_server_config();
    config.request_timeout_ms = -1;
    assert(!app.listen_config(config, error, api_handler, api_middleware));
    assert(error == SERVER_ERROR_INVALID_REQUEST_TIMEOUT);

    config = default_server_config();
    config.max_request_len = 0;
    assert(!app.listen_config(config, error, api_handler, api_middleware));
    assert(error == SERVER_ERROR_INVALID_REQUEST_LIMIT);

    config = default_server_config();
    config.max_response_len = MAX_HTTP_RESPONSE_LEN + 1;
    assert(!app.listen_config(config, error, api_handler, api_middleware));
    assert(error == SERVER_ERROR_INVALID_RESPONSE_LIMIT);
}

fn read_until_close(
    connection: u64,
    out:        u8[>..]&,
    out_error:  i64&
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
    assert(tcp_listen_ipv4(0x7F000001, 0, listener, out_port, out_error));
    assert(out_error == TCP_ERROR_NONE);
    assert(listener != 0);
    assert(out_port > 0);
    return listener;
}

fn test_config_serving_limits() {
    var app: Router<ApiHandler, ApiMiddleware> = new_router<ApiHandler, ApiMiddleware>();
    assert(app.get("/big", ApiHandler.Big) == RouterError.Ok);
    assert(app.get("/bad", ApiHandler.BadHeader) == RouterError.Ok);

    var error: i64 = 0;
    assert(tcp_init(error));
    var port: i32 = 0;
    let listener = open_listener(port, error);

    var config = default_server_config();
    config.max_request_len = 128;
    config.max_response_len = 128;

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET /big HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    var server_error: i64 = 0;
    assert(serve_routed_once_config(listener, app, config, server_error, api_handler, api_middleware));
    assert(server_error == TCP_ERROR_NONE);
    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(starts_with(response, "HTTP/1.1 200 OK\r\n"));
    assert(find(response, "\r\n\r\n0123456789") >= 0);
    assert(tcp_close(client, error));

    var small_response_config = default_server_config();
    small_response_config.max_request_len = 128;
    small_response_config.max_response_len = 32;
    var small_client: u64 = 0;
    assert(tcp_connect(port, small_client, error));
    assert(tcp_send(small_client, "GET /big HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    server_error = 0;
    assert(serve_routed_once_config(listener, app, small_response_config, server_error, api_handler, api_middleware));
    assert(server_error == SERVER_ERROR_RESPONSE_TOO_LARGE);
    var empty_response: u8[>..] = [];
    assert(read_until_close(small_client, empty_response, error));
    assert(empty_response.len == 0);
    assert(tcp_close(small_client, error));

    var bad_response_config = default_server_config();
    var invalid_client: u64 = 0;
    assert(tcp_connect(port, invalid_client, error));
    assert(tcp_send(invalid_client, "GET /bad HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    server_error = 0;
    assert(serve_routed_once_config(listener, app, bad_response_config, server_error, api_handler, api_middleware));
    assert(server_error == SERVER_ERROR_RESPONSE_INVALID);
    var invalid_response: u8[>..] = [];
    assert(read_until_close(invalid_client, invalid_response, error));
    assert(invalid_response.len == 0);
    assert(tcp_close(invalid_client, error));

    var limited_request_config = default_server_config();
    limited_request_config.max_request_len = 64;
    var large_client: u64 = 0;
    assert(tcp_connect(port, large_client, error));
    assert(tcp_send(large_client, "GET /big HTTP/1.1\r\nHost: localhost\r\nX-Pad: 012345678901234567890123456789012345678901234567890123456789\r\n\r\n", error));
    server_error = 0;
    assert(serve_routed_once_config(listener, app, limited_request_config, server_error, api_handler, api_middleware));
    assert(server_error == TCP_ERROR_NONE);
    var limited_response: u8[>..] = [];
    assert(read_until_close(large_client, limited_response, error));
    assert(starts_with(limited_response, "HTTP/1.1 413 Content Too Large\r\n"));
    assert(tcp_close(large_client, error));

    var timeout_config = default_server_config();
    timeout_config.recv_timeout_ms = 50;
    var silent_client: u64 = 0;
    assert(tcp_connect(port, silent_client, error));
    server_error = 0;
    assert(serve_routed_once_config(listener, app, timeout_config, server_error, api_handler, api_middleware));
    assert(server_error == TCP_ERROR_TIMEOUT);
    assert(tcp_close(silent_client, error));

    var recovery_client: u64 = 0;
    assert(tcp_connect(port, recovery_client, error));
    assert(tcp_send(recovery_client, "GET /big HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    var recovery_config = default_server_config();
    server_error = 0;
    assert(serve_routed_once_config(listener, app, recovery_config, server_error, api_handler, api_middleware));
    assert(server_error == TCP_ERROR_NONE);
    var recovery_response: u8[>..] = [];
    assert(read_until_close(recovery_client, recovery_response, error));
    assert(starts_with(recovery_response, "HTTP/1.1 200 OK\r\n"));
    assert(tcp_close(recovery_client, error));

    assert(tcp_close(listener, error));
    assert(tcp_cleanup(error));
}

fn test_config_invalid_rejected_before_accept() {
    var app: Router<ApiHandler, ApiMiddleware> = new_router<ApiHandler, ApiMiddleware>();
    assert(app.get("/", ApiHandler.Ok) == RouterError.Ok);

    var error: i64 = 0;
    assert(tcp_init(error));
    var port: i32 = 0;
    let listener = open_listener(port, error);
    var config = default_server_config();
    config.max_request_len = 0;

    var server_error: i64 = 0;
    assert(!serve_routed_once_config(listener, app, config, server_error, api_handler, api_middleware));
    assert(server_error == SERVER_ERROR_INVALID_REQUEST_LIMIT);

    assert(tcp_close(listener, error));
    assert(tcp_cleanup(error));
}

fn test_server_config_literal_defaults() {
    var config = ServerConfig {
        bind_address: "",
        port: 8080,
        recv_timeout_ms: SERVER_RECV_TIMEOUT_MS,
        send_timeout_ms: SERVER_SEND_TIMEOUT_MS,
        max_request_len: MAX_HTTP_REQUEST_LEN,
        max_response_len: MAX_HTTP_RESPONSE_LEN
    };
    config.bind_address.append("127.0.0.1");
    assert(config.request_timeout_ms == SERVER_REQUEST_TIMEOUT_MS);
    assert(validate_server_config(config) == ServerConfigError.Ok);
}

fn serve_routed_ok(
    listener: u64,
    app:      const Router<ApiHandler, ApiMiddleware>&,
    port:     i32,
) {
    var error: i64 = 0;
    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    var server_error: i64 = 0;
    let config = default_server_config();
    assert(serve_routed_once_config(
        listener,
        app,
        config,
        server_error,
        api_handler,
        api_middleware,
    ));
    assert(server_error == TCP_ERROR_NONE);
    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(error == TCP_ERROR_NONE);
    assert(starts_with(response, "HTTP/1.1 200 OK\r\n"));
    assert(find(response, "\r\n\r\nok") >= 0);
    assert(tcp_close(client, error));
}

fn assert_slow_request_cleanup(
    listener: u64,
    app:      const Router<ApiHandler, ApiMiddleware>&,
    port:     i32,
    config:   const ServerConfig&,
    payload:  const u8[:],
    expect_timeout: bool,
) {
    var error: i64 = 0;
    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    if payload.len > 0 {
        assert(tcp_send(client, payload, error));
    }
    var server_error: i64 = 0;
    let started = tcp_now_ms();
    assert(serve_routed_once_config(listener, app, config, server_error, api_handler, api_middleware));
    let elapsed = tcp_now_ms() - started;
    if expect_timeout {
        assert(server_error == TCP_ERROR_TIMEOUT);
        assert(elapsed >= 40);
        assert(elapsed < 2000);
    } else {
        assert(server_error == TCP_ERROR_NONE);
    }
    assert(tcp_close(client, error));
    serve_routed_ok(listener, app, port);
}

fn test_total_request_deadline_and_slow_clients() {
    var app: Router<ApiHandler, ApiMiddleware> = new_router<ApiHandler, ApiMiddleware>();
    assert(app.get("/", ApiHandler.Ok) == RouterError.Ok);

    var error: i64 = 0;
    assert(tcp_init(error));
    var port: i32 = 0;
    let listener = open_listener(port, error);

    var config = default_server_config();
    config.request_timeout_ms = 80;
    config.recv_timeout_ms = 3000;
    config.max_request_len = 256;
    config.max_response_len = 256;

    assert_slow_request_cleanup(listener, app, port, config, "", true);
    assert_slow_request_cleanup(listener, app, port, config, "GET /", true);
    assert_slow_request_cleanup(listener, app, port, config, "GET / HTTP/1.1\r\nHost: localhost\r\n", true);
    assert_slow_request_cleanup(listener, app, port, config, "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n\r\nhe", true);

    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET / HTTP/1.1\r\nHost: local", error));
    assert(tcp_close(client, error));
    var server_error: i64 = 0;
    assert(serve_routed_once_config(listener, app, config, server_error, api_handler, api_middleware));
    assert(server_error == TCP_ERROR_NONE);
    serve_routed_ok(listener, app, port);

    assert(tcp_close(listener, error));
    assert(tcp_cleanup(error));
}

fn test_header_count_and_request_limit_boundaries() {
    var error: i64 = 0;
    assert(tcp_init(error));
    var port: i32 = 0;
    let listener = open_listener(port, error);

    var config = default_server_config();
    config.max_request_len = 512;
    config.max_response_len = 512;

    var exact: u8[>..] = [];
    exact.append("GET / HTTP/1.1\r\nHost: localhost\r\nX-Pad: ");
    while exact.len < config.max_request_len - 4 {
        exact.push(65);
    }
    exact.append("\r\n\r\n");
    assert(exact.len == config.max_request_len);
    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, exact, error));
    var server_error: i64 = 0;
    assert(serve_http_once_config(listener, config, server_error));
    assert(server_error == TCP_ERROR_NONE);
    var response: u8[>..] = [];
    assert(read_until_close(client, response, error));
    assert(starts_with(response, "HTTP/1.1 200 OK\r\n"));
    assert(tcp_close(client, error));

    var many: u8[>..] = [];
    many.append("GET / HTTP/1.1\r\nHost: localhost\r\n");
    for i in 16 {
        many.append("X-Test: value\r\n");
    }
    many.append("\r\n");
    assert(many.len < config.max_request_len);
    client = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, many, error));
    server_error = 0;
    assert(serve_http_once_config(listener, config, server_error));
    assert(server_error == TCP_ERROR_NONE);
    var many_response: u8[>..] = [];
    assert(read_until_close(client, many_response, error));
    assert(starts_with(many_response, "HTTP/1.1 200 OK\r\n"));
    assert(tcp_close(client, error));

    var too_many: u8[>..] = [];
    too_many.append("GET / HTTP/1.1\r\nHost: localhost\r\n");
    for i in 64 {
        too_many.append("X-Test: value\r\n");
    }
    too_many.append("\r\n");
    assert(too_many.len > config.max_request_len);
    client = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, too_many, error));
    server_error = 0;
    assert(serve_http_once_config(listener, config, server_error));
    assert(server_error == TCP_ERROR_NONE);
    var too_many_response: u8[>..] = [];
    assert(read_until_close(client, too_many_response, error));
    assert(starts_with(too_many_response, "HTTP/1.1 413 Content Too Large\r\n"));
    assert(tcp_close(client, error));

    var huge_header: u8[>..] = [];
    huge_header.append("GET / HTTP/1.1\r\nHost: localhost\r\nX-Large: ");
    while huge_header.len < config.max_request_len + 128 {
        huge_header.push(66);
    }
    huge_header.append("\r\n\r\n");
    client = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, huge_header, error));
    server_error = 0;
    assert(serve_http_once_config(listener, config, server_error));
    assert(server_error == TCP_ERROR_NONE);
    var huge_response: u8[>..] = [];
    assert(read_until_close(client, huge_response, error));
    assert(starts_with(huge_response, "HTTP/1.1 413 Content Too Large\r\n"));
    assert(tcp_close(client, error));

    assert(tcp_close(listener, error));
    assert(tcp_cleanup(error));
}

fn test_response_limit_boundary_and_no_truncation() {
    let hello = build_hello_response();
    var probe: u8[..256] = [];
    assert(serialize_response_checked(hello, probe) == SerializeError.Ok);
    assert(probe.len > 1);

    var error: i64 = 0;
    assert(tcp_init(error));
    var port: i32 = 0;
    let listener = open_listener(port, error);

    var config = default_server_config();
    config.max_response_len = probe.len - 1;
    var client: u64 = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    var server_error: i64 = 0;
    assert(serve_http_once_config(listener, config, server_error));
    assert(server_error == SERVER_ERROR_RESPONSE_TOO_LARGE);
    var empty_response: u8[>..] = [];
    assert(read_until_close(client, empty_response, error));
    assert(empty_response.len == 0);
    assert(tcp_close(client, error));

    config.max_response_len = probe.len;
    client = 0;
    assert(tcp_connect(port, client, error));
    assert(tcp_send(client, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", error));
    server_error = 0;
    assert(serve_http_once_config(listener, config, server_error));
    assert(server_error == TCP_ERROR_NONE);
    var exact_response: u8[>..] = [];
    assert(read_until_close(client, exact_response, error));
    assert(exact_response.len == probe.len);
    for i in probe.len {
        assert(exact_response[i] == probe[i]);
    }
    assert(tcp_close(client, error));

    assert(tcp_close(listener, error));
    assert(tcp_cleanup(error));
}

fn main() {
    test_checked_serialization_errors();
    test_server_config_defaults_and_validation();
    test_server_config_literal_defaults();
    test_listen_config_validation();
    test_config_serving_limits();
    test_config_invalid_rejected_before_accept();
    test_total_request_deadline_and_slow_clients();
    test_header_count_and_request_limit_boundaries();
    test_response_limit_boundary_and_no_truncation();
    print("All API tests passed");
}
