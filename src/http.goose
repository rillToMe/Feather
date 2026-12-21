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
