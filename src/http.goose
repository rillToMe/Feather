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
    target: u8[],
    version: HttpVersion,
    body: u8[],
    headers: HttpHeader[>..],
}

struct HttpResponse {
    status: i32,
    body: u8[],
    headers: HttpHeader[>..]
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
    name: u8[],
    value: u8[]
) {
    headers.push(HttpHeader {
        name: copy(name),
        value: copy(value)
    });
}
