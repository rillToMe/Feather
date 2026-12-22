import http;
import tcp;

let MAX_HTTP_REQUEST_LEN = 16384;
let MAX_HTTP_RESPONSE_LEN = 16384;
let SERVER_ERROR_RESPONSE_TOO_LARGE = -5;
let SERVER_ERROR_RESPONSE_INVALID = -7;
let SERVER_ERROR_INVALID_BIND_ADDRESS = -8;
let SERVER_ERROR_INVALID_PORT = -9;
let SERVER_ERROR_INVALID_TIMEOUT = -10;
let SERVER_ERROR_INVALID_REQUEST_LIMIT = -11;
let SERVER_ERROR_INVALID_RESPONSE_LIMIT = -12;
let SERVER_ERROR_INVALID_REQUEST_TIMEOUT = -13;
let SERVER_RECV_TIMEOUT_MS = 5000;
let SERVER_SEND_TIMEOUT_MS = 5000;
let SERVER_REQUEST_TIMEOUT_MS = 5000;
let SERVER_DRAIN_TIMEOUT_MS = 100;
let MAX_HTTP_DRAIN_LEN = 65536;
let MAX_HTTP_DRAIN_READS = 8;
let HTTP_DRAIN_BUFFER_LEN = 8192;
let MAX_SERVER_BIND_ADDRESS_LEN = 15;

enum ServerConfigError {
    Ok,
    InvalidBindAddress,
    InvalidPort,
    InvalidTimeout,
    InvalidRequestLimit,
    InvalidResponseLimit,
    InvalidRequestTimeout
}

struct ServerConfig {
    bind_address: u8[..MAX_SERVER_BIND_ADDRESS_LEN],
    port: i32,
    recv_timeout_ms: i32,
    send_timeout_ms: i32,
    request_timeout_ms: i32 = SERVER_REQUEST_TIMEOUT_MS,
    max_request_len: i64,
    max_response_len: i64
}

fn default_server_config() -> ServerConfig {
    var config = ServerConfig {
        bind_address: "",
        port: 8080,
        recv_timeout_ms: SERVER_RECV_TIMEOUT_MS,
        send_timeout_ms: SERVER_SEND_TIMEOUT_MS,
        request_timeout_ms: SERVER_REQUEST_TIMEOUT_MS,
        max_request_len: MAX_HTTP_REQUEST_LEN,
        max_response_len: MAX_HTTP_RESPONSE_LEN
    };
    config.bind_address.append("127.0.0.1");
    return config;
}

fn parse_ipv4_address(text: const u8[:], out: u32&) -> bool {
    out = 0;
    if text.len == 0 || text.len > MAX_SERVER_BIND_ADDRESS_LEN {
        return false;
    }

    var value: u32 = 0;
    var octet: i64 = 0;
    var digits: i64 = 0;
    var parts: i64 = 0;
    for i in text.len {
        let c = text[i];
        if c >= 48 && c <= 57 {
            if digits == 0 && c == 48 && i + 1 < text.len {
                let next = text[i + 1];
                if next >= 48 && next <= 57 {
                    return false;
                }
            }
            if digits >= 3 {
                return false;
            }
            octet = octet * 10 + (c - 48);
            if octet > 255 {
                return false;
            }
            digits += 1;
        } else if c == 46 {
            if digits == 0 || parts >= 3 {
                return false;
            }
            value = value * 256 + (octet as u32);
            parts += 1;
            octet = 0;
            digits = 0;
        } else {
            return false;
        }
    }

    if digits == 0 || parts != 3 {
        return false;
    }
    value = value * 256 + (octet as u32);
    out = value;
    return true;
}

fn set_server_bind_address(
    config:  ServerConfig&,
    address: const u8[:]
) -> ServerConfigError {
    var parsed: u32 = 0;
    if !parse_ipv4_address(address, parsed) {
        return ServerConfigError.InvalidBindAddress;
    }
    config.bind_address.clear();
    config.bind_address.append(address);
    return ServerConfigError.Ok;
}

fn validate_server_config(config: const ServerConfig&) -> ServerConfigError {
    var address: u32 = 0;
    if !parse_ipv4_address(config.bind_address, address) {
        return ServerConfigError.InvalidBindAddress;
    }
    if config.port < 0 || config.port > 65535 {
        return ServerConfigError.InvalidPort;
    }
    if config.recv_timeout_ms < 0 || config.send_timeout_ms < 0 {
        return ServerConfigError.InvalidTimeout;
    }
    if config.request_timeout_ms < 0 {
        return ServerConfigError.InvalidRequestTimeout;
    }
    if config.max_request_len <= 0 || config.max_request_len > MAX_HTTP_REQUEST_LEN {
        return ServerConfigError.InvalidRequestLimit;
    }
    if config.max_response_len <= 0 || config.max_response_len > MAX_HTTP_RESPONSE_LEN {
        return ServerConfigError.InvalidResponseLimit;
    }
    return ServerConfigError.Ok;
}

fn server_config_error_message(error: ServerConfigError) -> const u8[:] {
    if error == ServerConfigError.Ok {
        return "configuration is valid";
    }
    if error == ServerConfigError.InvalidBindAddress {
        return "bind_address must be a canonical numeric IPv4 address such as 127.0.0.1";
    }
    if error == ServerConfigError.InvalidPort {
        return "port must be between 0 and 65535";
    }
    if error == ServerConfigError.InvalidTimeout {
        return "recv_timeout_ms and send_timeout_ms must be non-negative";
    }
    if error == ServerConfigError.InvalidRequestTimeout {
        return "request_timeout_ms must be non-negative";
    }
    if error == ServerConfigError.InvalidRequestLimit {
        return "max_request_len must be between 1 and MAX_HTTP_REQUEST_LEN";
    }
    if error == ServerConfigError.InvalidResponseLimit {
        return "max_response_len must be between 1 and MAX_HTTP_RESPONSE_LEN";
    }
    return "unknown server configuration error";
}

fn server_error_message(code: i64) -> const u8[:] {
    if code == 0 {
        return "ok";
    }
    if code == SERVER_ERROR_RESPONSE_TOO_LARGE {
        return "response exceeds ServerConfig.max_response_len";
    }
    if code == SERVER_ERROR_RESPONSE_INVALID {
        return "response contains an invalid header";
    }
    if code == SERVER_ERROR_INVALID_BIND_ADDRESS {
        return "bind_address must be a canonical numeric IPv4 address such as 127.0.0.1";
    }
    if code == SERVER_ERROR_INVALID_PORT {
        return "port must be between 0 and 65535";
    }
    if code == SERVER_ERROR_INVALID_TIMEOUT {
        return "recv_timeout_ms and send_timeout_ms must be non-negative";
    }
    if code == SERVER_ERROR_INVALID_REQUEST_LIMIT {
        return "max_request_len must be between 1 and MAX_HTTP_REQUEST_LEN";
    }
    if code == SERVER_ERROR_INVALID_RESPONSE_LIMIT {
        return "max_response_len must be between 1 and MAX_HTTP_RESPONSE_LEN";
    }
    if code == SERVER_ERROR_INVALID_REQUEST_TIMEOUT {
        return "request_timeout_ms must be non-negative";
    }
    if code == TCP_ERROR_INVALID_PORT {
        return "invalid port (must be 0..65535)";
    }
    if code == TCP_ERROR_INVALID_HANDLE {
        return "invalid transport handle";
    }
    if code == TCP_ERROR_INVALID_ARGUMENT {
        return "invalid transport argument";
    }
    if code == TCP_ERROR_SEND_FAILED {
        return "send failed";
    }
    if code == TCP_ERROR_INVALID_TIMEOUT {
        return "invalid socket timeout";
    }
    if code == TCP_ERROR_TIMEOUT {
        return "request or socket operation timed out";
    }
    return "Winsock transport error; see docs/tcp-transport.md";
}

fn server_config_error_code(error: ServerConfigError) -> i64 {
    if error == ServerConfigError.InvalidBindAddress {
        return SERVER_ERROR_INVALID_BIND_ADDRESS;
    }
    if error == ServerConfigError.InvalidPort {
        return SERVER_ERROR_INVALID_PORT;
    }
    if error == ServerConfigError.InvalidTimeout {
        return SERVER_ERROR_INVALID_TIMEOUT;
    }
    if error == ServerConfigError.InvalidRequestLimit {
        return SERVER_ERROR_INVALID_REQUEST_LIMIT;
    }
    if error == ServerConfigError.InvalidResponseLimit {
        return SERVER_ERROR_INVALID_RESPONSE_LIMIT;
    }
    if error == ServerConfigError.InvalidRequestTimeout {
        return SERVER_ERROR_INVALID_REQUEST_TIMEOUT;
    }
    return 0;
}

fn write_hello_response(response: HttpResponse&) {
    response.status = 200;
    response.headers.clear();
    response.body.clear();
    set_header(response, "Content-Type", "text/plain");
    set_header(response, "Connection", "close");
    set_body(response, "Hello from Feather!");
}

fn build_hello_response() -> HttpResponse {
    var response = new_response(200);
    write_hello_response(response);
    return response;
}

fn send_http_response(
    connection:      u64,
    response:        const HttpResponse&,
    method:          HttpMethod,
    max_response_len: i64,
    out_error:       i64&,
) -> bool {
    out_error = 0;

    var output: u8[..] = [..max_response_len];
    let serialized = serialize_response_checked(response, method, output);
    if serialized == SerializeError.InvalidHeader {
        out_error = SERVER_ERROR_RESPONSE_INVALID;
        return false;
    }
    if serialized == SerializeError.BufferTooSmall {
        out_error = SERVER_ERROR_RESPONSE_TOO_LARGE;
        return false;
    }

    return tcp_send(connection, output, out_error);
}

fn parse_error_status(error: ParseError) -> i32 {
    if error == ParseError.TargetTooLong {
        return 414;
    }
    if error == ParseError.BodyTooLarge {
        return 413;
    }
    if error == ParseError.UnsupportedMethod {
        return 501;
    }
    if error == ParseError.UnsupportedVersion {
        return 505;
    }
    if error == ParseError.UnsupportedTransferEncoding {
        return 501;
    }
    return 400;
}

fn send_error_response(
    connection:       u64,
    status:           i32,
    max_response_len: i64,
    out_error:        i64&,
) -> bool {
    var response = new_response(status);
    set_header(response, "Content-Type", "text/plain");
    set_header(response, "Connection", "close");
    set_body(response, http_reason_phrase(status));
    return send_http_response(
        connection,
        response,
        HttpMethod.Get,
        max_response_len,
        out_error,
    );
}

fn finish_http_connection(connection: u64, drain: bool, out_error: i64&) {
    var shutdown_error: i64 = 0;
    let shutdown_ok = tcp_shutdown_send(connection, shutdown_error);

    if drain && shutdown_ok {
        var timeout_error: i64 = 0;
        let timeout_ok = tcp_set_timeouts(
            connection,
            SERVER_DRAIN_TIMEOUT_MS,
            SERVER_SEND_TIMEOUT_MS,
            timeout_error,
        );
        if timeout_ok {
            var drain_buffer: u8[..HTTP_DRAIN_BUFFER_LEN] = [];
            drain_buffer.resize(HTTP_DRAIN_BUFFER_LEN, 0);
            var drained: i64 = 0;
            var drain_reads = 0;
            while drained < MAX_HTTP_DRAIN_LEN && drain_reads < MAX_HTTP_DRAIN_READS {
                var recv_error: i64 = 0;
                let n = tcp_recv(
                    connection,
                    drain_buffer[0..HTTP_DRAIN_BUFFER_LEN],
                    recv_error,
                );
                drain_reads += 1;
                if n <= 0 {
                    break;
                }
                drained += n;
            }
        }
    }

    var close_error: i64 = 0;
    if !tcp_close(connection, close_error) && out_error == 0 {
        out_error = close_error;
    }
}

fn receive_http_bytes(
    connection:          u64,
    config:              const ServerConfig&,
    request_deadline_ms: i64,
    buffer:              u8[:],
    out_error:           i64&,
) -> i64 {
    var deadline_ms = request_deadline_ms;
    if config.recv_timeout_ms > 0 {
        let op_deadline_ms = tcp_now_ms() + config.recv_timeout_ms;
        if deadline_ms == 0 || op_deadline_ms < deadline_ms {
            deadline_ms = op_deadline_ms;
        }
    }
    if deadline_ms > 0 {
        return tcp_recv_until(connection, buffer, deadline_ms, out_error);
    }
    return tcp_recv(connection, buffer, out_error);
}

fn handle_http_connection_config_with<RespondF>(
    connection: u64,
    config:     const ServerConfig&,
    out_error:  i64&,
) -> bool {
    out_error = 0;

    let config_error = validate_server_config(config);
    if config_error != ServerConfigError.Ok {
        out_error = server_config_error_code(config_error);
        var close_error: i64 = 0;
        tcp_close(connection, close_error);
        return false;
    }

    var timeout_error: i64 = 0;
    if !tcp_set_timeouts(
        connection,
        config.recv_timeout_ms,
        config.send_timeout_ms,
        timeout_error,
    ) {
        var close_error: i64 = 0;
        tcp_close(connection, close_error);
        out_error = timeout_error;
        return false;
    }

    var request_deadline_ms: i64 = 0;
    if config.request_timeout_ms > 0 {
        request_deadline_ms = tcp_now_ms() + config.request_timeout_ms;
    }

    let request_limit = config.max_request_len;
    var input: u8[..] = [..request_limit];
    input.resize(request_limit, 0);
    var received: i64 = 0;

    var request = HttpRequest {
        method:  HttpMethod.Get,
        target:  "",
        version: HttpVersion.Http11,
        body:    "",
        headers: [],
    };

    var responded = false;
    var needs_drain = false;
    var keep_going = true;

    while keep_going {
        if received > 0 {
            let result = parse_request(input[..received], request);
            if result.status == ParseStatus.Ok {
                needs_drain = result.consumed < received;
                var response = new_response(200);
                RespondF(request, response);
                responded = send_http_response(
                    connection,
                    response,
                    request.method,
                    config.max_response_len,
                    out_error,
                );
                keep_going = false;
                continue;
            }
            if result.status == ParseStatus.Error {
                needs_drain = true;
                let status = parse_error_status(result.error);
                responded = send_error_response(
                    connection,
                    status,
                    config.max_response_len,
                    out_error,
                );
                keep_going = false;
                continue;
            }
        }

        if received == request_limit {
            needs_drain = true;
            responded = send_error_response(
                connection,
                413,
                config.max_response_len,
                out_error,
            );
            keep_going = false;
            continue;
        }

        let n = receive_http_bytes(
            connection,
            config,
            request_deadline_ms,
            input[received..request_limit],
            out_error,
        );
        if n <= 0 {
            keep_going = false;
            continue;
        }
        received += n;
    }

    finish_http_connection(connection, needs_drain, out_error);
    return responded;
}

fn handle_http_connection_with<RespondF>(
    connection: u64,
    out_error:  i64&,
) -> bool {
    let config = default_server_config();
    return handle_http_connection_config_with(
        connection,
        config,
        out_error,
        RespondF,
    );
}

fn handle_http_connection(connection: u64, out_error: i64&) -> bool {
    fn respond(request: HttpRequest&, response: HttpResponse&) {
        write_hello_response(response);
    }
    return handle_http_connection_with(connection, out_error, respond);
}

fn serve_http_once_config(
    listener:  u64,
    config:    const ServerConfig&,
    out_error: i64&,
) -> bool {
    out_error = 0;

    let config_error = validate_server_config(config);
    if config_error != ServerConfigError.Ok {
        out_error = server_config_error_code(config_error);
        return false;
    }

    var connection: u64 = 0;
    if !tcp_accept(listener, connection, out_error) {
        return false;
    }

    var connection_error: i64 = 0;
    fn respond(request: HttpRequest&, response: HttpResponse&) {
        write_hello_response(response);
    }
    handle_http_connection_config_with(
        connection,
        config,
        connection_error,
        respond,
    );
    out_error = connection_error;
    return true;
}

fn serve_http_once(listener: u64, out_error: i64&) -> bool {
    let config = default_server_config();
    return serve_http_once_config(listener, config, out_error);
}
