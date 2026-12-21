import feather from "../src";
import std;

fn make_get_request() -> HttpRequest {
    var request = HttpRequest {
        method: HttpMethod.Get,
        target: "/users",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };

    add_header(request.headers, "Host", "localhost");
    add_header(request.headers, "Accept", "application/json");
    return request;
}

fn test_get_request_serialization() {
    var request = make_get_request();
    var out: u8[..256] = [];

    assert(serialize_request(request, out));
    assert(out == "GET /users HTTP/1.1\r\nHost: localhost\r\nAccept: application/json\r\n\r\n");
}

fn test_post_request_with_body() {
    var request = HttpRequest {
        method: HttpMethod.Post,
        target: "/submit",
        version: HttpVersion.Http11,
        body: "name=feather",
        headers: []
    };

    add_header(request.headers, "Content-Type", "application/x-www-form-urlencoded");

    var out: u8[..256] = [];
    assert(serialize_request(request, out));
    assert(out == "POST /submit HTTP/1.1\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 12\r\n\r\nname=feather");
}

fn test_http_versions() {
    var request = HttpRequest {
        method: HttpMethod.Get,
        target: "/legacy",
        version: HttpVersion.Http10,
        body: "",
        headers: []
    };

    add_header(request.headers, "Host", "example.com");

    var request_out: u8[..256] = [];
    assert(serialize_request(request, request_out));
    assert(request_out == "GET /legacy HTTP/1.0\r\nHost: example.com\r\n\r\n");

    var response = new_response(200);
    set_body(response, "Hello");

    var response_out: u8[..256] = [];
    assert(serialize_response(response, HttpVersion.Http10, response_out));
    assert(response_out == "HTTP/1.0 200 OK\r\nContent-Length: 5\r\n\r\nHello");
}

fn test_response_200() {
    var response = new_response(200);
    set_header(response, "Content-Type", "text/plain");
    set_body(response, "Hello");

    var out: u8[..256] = [];
    assert(serialize_response(response, out));
    assert(out == "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nHello");
}

fn test_response_404() {
    var response = new_response(404);

    var out: u8[..256] = [];
    assert(serialize_response(response, out));
    assert(out == "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n");
}

fn test_response_empty_body() {
    var response = new_response(200);
    set_header(response, "Content-Type", "text/plain");

    var out: u8[..256] = [];
    assert(serialize_response(response, out));
    assert(out == "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 0\r\n\r\n");
}

fn test_response_multiple_headers() {
    var response = new_response(200);
    set_header(response, "Content-Type", "text/plain");
    add_header(response.headers, "Cache-Control", "no-cache");
    add_header(response.headers, "X-Trace", "abc");
    set_body(response, "Hello");

    var out: u8[..256] = [];
    assert(serialize_response(response, out));
    assert(out == "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-cache\r\nX-Trace: abc\r\nContent-Length: 5\r\n\r\nHello");
}

fn test_binary_body() {
    var body: u8[>..] = [];
    body.push(0);
    body.push(255);
    body.push(65);

    var response = new_response(200);
    set_body(response, body);

    var out: u8[..256] = [];
    assert(serialize_response(response, out));

    var expected: u8[..256] = [];
    expected.append("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\n");
    expected.push(0);
    expected.push(255);
    expected.push(65);

    assert(out == expected);
}

fn test_content_length_replacement() {
    var request = HttpRequest {
        method: HttpMethod.Post,
        target: "/data",
        version: HttpVersion.Http11,
        body: "abc",
        headers: []
    };

    add_header(request.headers, "Content-Length", "999");
    add_header(request.headers, "X-Keep", "yes");

    var request_out: u8[..256] = [];
    assert(serialize_request(request, request_out));
    assert(request_out == "POST /data HTTP/1.1\r\nX-Keep: yes\r\nContent-Length: 3\r\n\r\nabc");

    var empty_request = HttpRequest {
        method: HttpMethod.Get,
        target: "/empty",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };
    add_header(empty_request.headers, "Content-Length", "999");

    var empty_out: u8[..256] = [];
    assert(serialize_request(empty_request, empty_out));
    assert(empty_out == "GET /empty HTTP/1.1\r\nContent-Length: 0\r\n\r\n");

    var response = new_response(200);
    add_header(response.headers, "Content-Length", "999");
    set_body(response, "four");

    var response_out: u8[..256] = [];
    assert(serialize_response(response, response_out));
    assert(response_out == "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nfour");
}

fn test_head_and_bodyless_responses() {
    var response = new_response(200);
    set_header(response, "Content-Type", "text/plain");
    set_body(response, "Hello");

    var head_out: u8[..256] = [];
    assert(serialize_response(response, HttpMethod.Head, head_out));
    assert(head_out == "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\n");

    var head_http10_out: u8[..256] = [];
    assert(serialize_response(response, HttpMethod.Head, HttpVersion.Http10, head_http10_out));
    assert(head_http10_out == "HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\n");

    var no_content = new_response(204);
    add_header(no_content.headers, "Content-Length", "5");
    set_body(no_content, "ignored");

    var no_content_out: u8[..256] = [];
    assert(serialize_response(no_content, no_content_out));
    assert(no_content_out == "HTTP/1.1 204 No Content\r\n\r\n");

    var reset_content = new_response(205);
    set_body(reset_content, "ignored");

    var reset_out: u8[..256] = [];
    assert(serialize_response(reset_content, reset_out));
    assert(reset_out == "HTTP/1.1 205 Reset Content\r\nContent-Length: 0\r\n\r\n");

    var not_modified = new_response(304);
    set_body(not_modified, "ignored");

    var not_modified_out: u8[..256] = [];
    assert(serialize_response(not_modified, not_modified_out));
    assert(not_modified_out == "HTTP/1.1 304 Not Modified\r\nContent-Length: 7\r\n\r\n");
}

fn test_buffer_capacity_failure() {
    var request = make_get_request();

    var small: u8[..16] = [];
    assert(!serialize_request(request, small));
    assert(small.len == 0);

    var prefixed: u8[..40] = [];
    prefixed.append("PRE:");
    assert(!serialize_request(request, prefixed));
    assert(prefixed == "PRE:");

    var response = new_response(200);
    set_body(response, "abcdef");

    var body_overflow: u8[..46] = [];
    body_overflow.append("PRE:");
    assert(!serialize_response(response, body_overflow));
    assert(body_overflow == "PRE:");

    var dynamic: u8[..] = [..16];
    assert(!serialize_request(request, dynamic));
    assert(dynamic.len == 0);

    var dynamic_ok: u8[..] = [..256];
    assert(serialize_request(request, dynamic_ok));
    assert(dynamic_ok.len == 66);
}

fn test_invalid_header_name_serialization() {
    var response = new_response(200);
    response.headers.push(HttpHeader {
        name: str("Bad Name"),
        value: str("value")
    });
    set_body(response, "Hello");

    assert(validate_response_headers(response) == HttpHeaderError.InvalidName);

    var out: u8[..256] = [];
    out.append("PRE:");
    assert(!serialize_response(response, out));
    assert(out == "PRE:");
    assert(!serialize_response(response, HttpMethod.Head, out));
    assert(out == "PRE:");
}

fn test_header_value_injection_rejected() {
    var response = new_response(200);
    response.headers.push(HttpHeader {
        name: str("X-Test"),
        value: str("safe\r\nX-Injected: yes")
    });

    assert(validate_response_headers(response) == HttpHeaderError.InvalidValue);

    var out: u8[..256] = [];
    assert(!serialize_response(response, out));
    assert(out.len == 0);
    assert(find(out, "X-Injected") < 0);

    var lf_response = new_response(200);
    lf_response.headers.push(HttpHeader {
        name: str("X-Test"),
        value: str("safe\nX-Injected: yes")
    });
    assert(validate_response_headers(lf_response) == HttpHeaderError.InvalidValue);
    assert(!serialize_response(lf_response, out));
    assert(out.len == 0);

    var cr_response = new_response(200);
    cr_response.headers.push(HttpHeader {
        name: str("X-Test"),
        value: str("safe\rX-Injected: yes")
    });
    assert(validate_response_headers(cr_response) == HttpHeaderError.InvalidValue);
    assert(!serialize_response(cr_response, out));
    assert(out.len == 0);
}

fn test_request_header_injection_rejected() {
    var request = HttpRequest {
        method:  HttpMethod.Get,
        target:  "/",
        version: HttpVersion.Http11,
        body:    "",
        headers: []
    };
    request.headers.push(HttpHeader {
        name: str("X-Test"),
        value: str("safe\r\nX-Injected: yes")
    });

    var out: u8[..256] = [];
    out.append("PRE:");
    assert(!serialize_request(request, out));
    assert(out == "PRE:");

    var bad_name = HttpRequest {
        method:  HttpMethod.Get,
        target:  "/",
        version: HttpVersion.Http11,
        body:    "",
        headers: []
    };
    bad_name.headers.push(HttpHeader {
        name: str("Bad Name"),
        value: str("value")
    });
    assert(!serialize_request(bad_name, out));
    assert(out == "PRE:");
}

fn main() {
    test_get_request_serialization();
    test_post_request_with_body();
    test_http_versions();
    test_response_200();
    test_response_404();
    test_response_empty_body();
    test_response_multiple_headers();
    test_binary_body();
    test_content_length_replacement();
    test_head_and_bodyless_responses();
    test_buffer_capacity_failure();
    test_invalid_header_name_serialization();
    test_header_value_injection_rejected();
    test_request_header_injection_rejected();
    print("All HTTP serialization tests passed");
}
