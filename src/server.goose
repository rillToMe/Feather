import http;
import tcp;

let MAX_HTTP_REQUEST_LEN = 16384;
let MAX_HTTP_RESPONSE_LEN = 16384;
let SERVER_ERROR_RESPONSE_TOO_LARGE = -5;
let SERVER_RECV_TIMEOUT_MS = 5000;
let SERVER_SEND_TIMEOUT_MS = 5000;
let SERVER_DRAIN_TIMEOUT_MS = 100;
let MAX_HTTP_DRAIN_LEN = 65536;
let MAX_HTTP_DRAIN_READS = 8;
let HTTP_DRAIN_BUFFER_LEN = 8192;

fn build_hello_response() -> HttpResponse {
    var response = new_response(200);
    set_header(response, "Content-Type", "text/plain");
    set_header(response, "Connection", "close");
    set_body(response, "Hello from Feather!");
    return response;
}

fn send_http_response(
    connection: u64,
    response:   const HttpResponse&,
    method:     HttpMethod,
    out_error:  i64&,
) -> bool {
    out_error = 0;

    var output: u8[..MAX_HTTP_RESPONSE_LEN] = [];
    if !serialize_response(response, method, output) {
        out_error = SERVER_ERROR_RESPONSE_TOO_LARGE;
        return false;
    }

    return tcp_send(connection, output, out_error);
}

fn send_error_response(
    connection: u64,
    status:     i32,
    out_error:  i64&,
) -> bool {
    var response = new_response(status);
    set_header(response, "Content-Type", "text/plain");
    set_header(response, "Connection", "close");
    set_body(response, http_reason_phrase(status));
    return send_http_response(connection, response, HttpMethod.Get, out_error);
}

fn finish_http_connection(connection: u64, drain: bool, out_error: i64&) {
    var ignored: i64 = 0;
    tcp_shutdown_send(connection, ignored);

    if drain {
        tcp_set_timeouts(
            connection,
            SERVER_DRAIN_TIMEOUT_MS,
            SERVER_SEND_TIMEOUT_MS,
            ignored,
        );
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

    var close_error: i64 = 0;
    if !tcp_close(connection, close_error) && out_error == 0 {
        out_error = close_error;
    }
}

fn handle_http_connection(connection: u64, out_error: i64&) -> bool {
    out_error = 0;

    var input: u8[..MAX_HTTP_REQUEST_LEN] = [];
    input.resize(MAX_HTTP_REQUEST_LEN, 0);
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
                var response = build_hello_response();
                responded = send_http_response(
                    connection,
                    response,
                    request.method,
                    out_error,
                );
                keep_going = false;
                continue;
            }
            if result.status == ParseStatus.Error {
                needs_drain = true;
                var status: i32 = 400;
                if result.error == ParseError.TargetTooLong {
                    status = 414;
                } else if result.error == ParseError.BodyTooLarge {
                    status = 413;
                } else if result.error == ParseError.UnsupportedMethod {
                    status = 501;
                } else if result.error == ParseError.UnsupportedVersion {
                    status = 505;
                } else if result.error == ParseError.UnsupportedTransferEncoding {
                    status = 501;
                }
                responded = send_error_response(connection, status, out_error);
                keep_going = false;
                continue;
            }
        }

        if received == MAX_HTTP_REQUEST_LEN {
            needs_drain = true;
            responded = send_error_response(connection, 413, out_error);
            keep_going = false;
            continue;
        }

        let n = tcp_recv(
            connection,
            input[received..MAX_HTTP_REQUEST_LEN],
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

fn serve_http_once(listener: u64, out_error: i64&) -> bool {
    out_error = 0;

    var connection: u64 = 0;
    if !tcp_accept(listener, connection, out_error) {
        return false;
    }

    var timeout_error: i64 = 0;
    if !tcp_set_timeouts(
        connection,
        SERVER_RECV_TIMEOUT_MS,
        SERVER_SEND_TIMEOUT_MS,
        timeout_error,
    ) {
        var close_error: i64 = 0;
        tcp_close(connection, close_error);
        out_error = timeout_error;
        return true;
    }

    var connection_error: i64 = 0;
    handle_http_connection(connection, connection_error);
    out_error = connection_error;
    return true;
}
