let MAX_HTTP_TARGET_LEN = 2048;
let MAX_HTTP_BODY_LEN = 8192;

enum HttpMethod {
    Get,
    Head,
    Post,
    Put,
    Delete,
    Connect,
    Options,
    Trace,
    Patch
}

enum HttpVersion {
    Http10,
    Http11
}

struct HttpHeader {
    name: u8[],
    value: u8[]
}

struct HttpRequest {
    method: HttpMethod,
    target: u8[..MAX_HTTP_TARGET_LEN],
    version: HttpVersion,
    body: u8[..MAX_HTTP_BODY_LEN],
    headers: HttpHeader[>..],
}

struct HttpResponse {
    status: i32,
    body: u8[..MAX_HTTP_BODY_LEN],
    headers: HttpHeader[>..]
}

fn is_informational_status(status: i32) -> bool {
    status >= 100 && status < 200
}

fn is_success_status(status: i32) -> bool {
    status >= 200 && status < 300
}

fn is_redirect_status(status: i32) -> bool {
    status >= 300 && status < 400
}

fn is_client_error_status(status: i32) -> bool {
    status >= 400 && status < 500
}

fn is_server_error_status(status: i32) -> bool {
    status >= 500 && status < 600
}

fn add_header(
    headers: HttpHeader[>..]&,
    name: const u8[:],
    value: const u8[:]
) {
    headers.push(HttpHeader {
        name: str(name),
        value: str(value)
    });
}

fn get_header(
    headers: HttpHeader[>..]&,
    name: const u8[:]
) -> u8[:] {
    for header in headers {
        if header_name_equals(header.name, name) {
            return header.value;
        }
    }

    return "";
}

fn ascii_lower(c: u8) -> u8 {
    if c >= 65 && c <= 90 {
        return c + 32;
    }

    return c;
}

fn header_name_equals(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len {
        return false;
    }

    for i in a.len {
        if ascii_lower(a[i]) != ascii_lower(b[i]) {
            return false;
        }
    }

    return true;
}

fn has_header(
    headers: HttpHeader[>..]&,
    name: const u8[:]
) -> bool {
    for header in headers {
        if header_name_equals(header.name, name) {
            return true;
        }
    }

    return false;
}

fn remove_header(
    headers: HttpHeader[>..]&,
    name: const u8[:]
) {
    var remaining: HttpHeader[>..] = [];

    for header in headers {
        if !header_name_equals(header.name, name) {
            remaining.push(copy(header));
        }
    }

    headers.clear();

    for header in remaining {
        headers.push(copy(header));
    }
}

fn new_response(status: i32) -> HttpResponse {
    return HttpResponse {
        status: status,
        headers: [],
        body: []
    };
}

fn set_status(response: HttpResponse&, status: i32) {
    response.status = status;
}

fn set_body(response: HttpResponse&, body: const u8[:]) {
    response.body.clear();
    response.body.append(body);
}

fn set_header(
    response: HttpResponse&,
    name: const u8[:],
    value: const u8[:]
) {
    remove_header(response.headers, name);
    add_header(response.headers, name, value);
}

fn http_write_bytes<B>(out: B&, bytes: const u8[:]) -> bool {
    if bytes.len > out.cap - out.len {
        return false;
    }

    out.append(bytes);
    return true;
}

fn http_write_i64<B>(out: B&, value: i64) -> bool {
    var temp: u8[..32] = [];
    format(temp, value);
    return http_write_bytes(out, temp);
}

fn http_write_header<B>(
    out: B&,
    name: const u8[:],
    value: const u8[:]
) -> bool {
    if !http_write_bytes(out, name) {
        return false;
    }

    if !http_write_bytes(out, ": ") {
        return false;
    }

    if !http_write_bytes(out, value) {
        return false;
    }

    return http_write_bytes(out, "\r\n");
}

fn http_method_name(method: HttpMethod) -> const u8[:] {
    if method == HttpMethod.Get {
        return "GET";
    }
    if method == HttpMethod.Head {
        return "HEAD";
    }
    if method == HttpMethod.Post {
        return "POST";
    }
    if method == HttpMethod.Put {
        return "PUT";
    }
    if method == HttpMethod.Delete {
        return "DELETE";
    }
    if method == HttpMethod.Connect {
        return "CONNECT";
    }
    if method == HttpMethod.Options {
        return "OPTIONS";
    }
    if method == HttpMethod.Trace {
        return "TRACE";
    }
    if method == HttpMethod.Patch {
        return "PATCH";
    }
    return "";
}

fn http_version_name(version: HttpVersion) -> const u8[:] {
    if version == HttpVersion.Http10 {
        return "HTTP/1.0";
    }
    return "HTTP/1.1";
}

fn http_reason_phrase(status: i32) -> const u8[:] {
    if status == 100 { return "Continue"; }
    if status == 101 { return "Switching Protocols"; }
    if status == 102 { return "Processing"; }
    if status == 103 { return "Early Hints"; }
    if status == 200 { return "OK"; }
    if status == 201 { return "Created"; }
    if status == 202 { return "Accepted"; }
    if status == 203 { return "Non-Authoritative Information"; }
    if status == 204 { return "No Content"; }
    if status == 205 { return "Reset Content"; }
    if status == 206 { return "Partial Content"; }
    if status == 207 { return "Multi-Status"; }
    if status == 208 { return "Already Reported"; }
    if status == 226 { return "IM Used"; }
    if status == 300 { return "Multiple Choices"; }
    if status == 301 { return "Moved Permanently"; }
    if status == 302 { return "Found"; }
    if status == 303 { return "See Other"; }
    if status == 304 { return "Not Modified"; }
    if status == 305 { return "Use Proxy"; }
    if status == 307 { return "Temporary Redirect"; }
    if status == 308 { return "Permanent Redirect"; }
    if status == 400 { return "Bad Request"; }
    if status == 401 { return "Unauthorized"; }
    if status == 402 { return "Payment Required"; }
    if status == 403 { return "Forbidden"; }
    if status == 404 { return "Not Found"; }
    if status == 405 { return "Method Not Allowed"; }
    if status == 406 { return "Not Acceptable"; }
    if status == 407 { return "Proxy Authentication Required"; }
    if status == 408 { return "Request Timeout"; }
    if status == 409 { return "Conflict"; }
    if status == 410 { return "Gone"; }
    if status == 411 { return "Length Required"; }
    if status == 412 { return "Precondition Failed"; }
    if status == 413 { return "Content Too Large"; }
    if status == 414 { return "URI Too Long"; }
    if status == 415 { return "Unsupported Media Type"; }
    if status == 416 { return "Range Not Satisfiable"; }
    if status == 417 { return "Expectation Failed"; }
    if status == 418 { return "I'm a Teapot"; }
    if status == 421 { return "Misdirected Request"; }
    if status == 422 { return "Unprocessable Content"; }
    if status == 423 { return "Locked"; }
    if status == 424 { return "Failed Dependency"; }
    if status == 425 { return "Too Early"; }
    if status == 426 { return "Upgrade Required"; }
    if status == 428 { return "Precondition Required"; }
    if status == 429 { return "Too Many Requests"; }
    if status == 431 { return "Request Header Fields Too Large"; }
    if status == 451 { return "Unavailable For Legal Reasons"; }
    if status == 500 { return "Internal Server Error"; }
    if status == 501 { return "Not Implemented"; }
    if status == 502 { return "Bad Gateway"; }
    if status == 503 { return "Service Unavailable"; }
    if status == 504 { return "Gateway Timeout"; }
    if status == 505 { return "HTTP Version Not Supported"; }
    if status == 506 { return "Variant Also Negotiates"; }
    if status == 507 { return "Insufficient Storage"; }
    if status == 508 { return "Loop Detected"; }
    if status == 510 { return "Not Extended"; }
    if status == 511 { return "Network Authentication Required"; }
    return "Unknown";
}

fn http_status_is_bodyless(status: i32) -> bool {
    is_informational_status(status) || status == 204 || status == 205 || status == 304
}

fn http_status_forbids_content_length(status: i32) -> bool {
    is_informational_status(status) || status == 204
}

fn serialize_request<B>(request: const HttpRequest&, out: B&) -> bool {
    let start = out.len;

    if !http_write_bytes(out, http_method_name(request.method)) {
        out.resize(start);
        return false;
    }

    if !http_write_bytes(out, " ") {
        out.resize(start);
        return false;
    }

    if !http_write_bytes(out, request.target) {
        out.resize(start);
        return false;
    }

    if !http_write_bytes(out, " ") {
        out.resize(start);
        return false;
    }

    if !http_write_bytes(out, http_version_name(request.version)) {
        out.resize(start);
        return false;
    }

    if !http_write_bytes(out, "\r\n") {
        out.resize(start);
        return false;
    }

    var had_content_length = false;

    for header in request.headers {
        if header_name_equals(header.name, "Content-Length") {
            had_content_length = true;
        } else {
            if !http_write_header(out, header.name, header.value) {
                out.resize(start);
                return false;
            }
        }
    }

    if request.body.len > 0 || had_content_length {
        if !http_write_bytes(out, "Content-Length: ") {
            out.resize(start);
            return false;
        }

        if !http_write_i64(out, request.body.len) {
            out.resize(start);
            return false;
        }

        if !http_write_bytes(out, "\r\n") {
            out.resize(start);
            return false;
        }
    }

    if !http_write_bytes(out, "\r\n") {
        out.resize(start);
        return false;
    }

    if request.body.len > 0 {
        if !http_write_bytes(out, request.body) {
            out.resize(start);
            return false;
        }
    }

    return true;
}

fn http_serialize_response<B>(
    response: const HttpResponse&,
    method: HttpMethod,
    version: HttpVersion,
    out: B&
) -> bool {
    let start = out.len;

    if !http_write_bytes(out, http_version_name(version)) {
        out.resize(start);
        return false;
    }

    if !http_write_bytes(out, " ") {
        out.resize(start);
        return false;
    }

    if !http_write_i64(out, response.status as i64) {
        out.resize(start);
        return false;
    }

    if !http_write_bytes(out, " ") {
        out.resize(start);
        return false;
    }

    if !http_write_bytes(out, http_reason_phrase(response.status)) {
        out.resize(start);
        return false;
    }

    if !http_write_bytes(out, "\r\n") {
        out.resize(start);
        return false;
    }

    for header in response.headers {
        if !header_name_equals(header.name, "Content-Length") {
            if !http_write_header(out, header.name, header.value) {
                out.resize(start);
                return false;
            }
        }
    }

    if !http_status_forbids_content_length(response.status) {
        var content_length = response.body.len;

        if response.status == 205 {
            content_length = 0;
        }

        if !http_write_bytes(out, "Content-Length: ") {
            out.resize(start);
            return false;
        }

        if !http_write_i64(out, content_length) {
            out.resize(start);
            return false;
        }

        if !http_write_bytes(out, "\r\n") {
            out.resize(start);
            return false;
        }
    }

    if !http_write_bytes(out, "\r\n") {
        out.resize(start);
        return false;
    }

    if method != HttpMethod.Head && !http_status_is_bodyless(response.status) {
        if !http_write_bytes(out, response.body) {
            out.resize(start);
            return false;
        }
    }

    return true;
}

fn serialize_response<B>(response: const HttpResponse&, out: B&) -> bool {
    return http_serialize_response(response, HttpMethod.Get, HttpVersion.Http11, out);
}

fn serialize_response<B>(
    response: const HttpResponse&,
    version: HttpVersion,
    out: B&
) -> bool {
    return http_serialize_response(response, HttpMethod.Get, version, out);
}

fn serialize_response<B>(
    response: const HttpResponse&,
    method: HttpMethod,
    out: B&
) -> bool {
    return http_serialize_response(response, method, HttpVersion.Http11, out);
}

fn serialize_response<B>(
    response: const HttpResponse&,
    method: HttpMethod,
    version: HttpVersion,
    out: B&
) -> bool {
    return http_serialize_response(response, method, version, out);
}
