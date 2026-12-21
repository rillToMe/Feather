import feather from "../src";

fn empty_request() -> HttpRequest {
    return HttpRequest {
        method: HttpMethod.Get,
        target: "",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };
}

fn assert_parse_error(input: const u8[:], expected: ParseError) {
    var request = empty_request();
    let result = parse_request(input, request);
    assert(result.status == ParseStatus.Error);
    assert(result.error == expected);
    assert(result.consumed == 0);
}

fn assert_incomplete(input: const u8[:]) {
    var request = empty_request();
    let result = parse_request(input, request);
    assert(result.status == ParseStatus.Incomplete);
    assert(result.error == ParseError.NoError);
    assert(result.consumed == 0);
}

fn test_basic_get() {
    let input = "GET /users HTTP/1.1\r\nHost: localhost\r\n\r\n";
    var request = empty_request();
    let result = parse_request(input, request);

    assert(result.status == ParseStatus.Ok);
    assert(result.error == ParseError.NoError);
    assert(result.consumed == input.len);
    assert(request.method == HttpMethod.Get);
    assert(request.target == "/users");
    assert(request.version == HttpVersion.Http11);
    assert(request.body.len == 0);
    assert(request.headers.len == 1);
    assert(get_header(request.headers, "Host") == "localhost");
}

fn test_http_10() {
    let input = "GET /legacy HTTP/1.0\r\n\r\n";
    var request = empty_request();
    let result = parse_request(input, request);

    assert(result.status == ParseStatus.Ok);
    assert(result.consumed == input.len);
    assert(request.method == HttpMethod.Get);
    assert(request.target == "/legacy");
    assert(request.version == HttpVersion.Http10);
    assert(request.headers.len == 0);
    assert(request.body.len == 0);
}

fn test_post_with_content_length() {
    let input = "POST /submit HTTP/1.1\r\nHost: example.com\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello";
    var request = empty_request();
    let result = parse_request(input, request);

    assert(result.status == ParseStatus.Ok);
    assert(result.consumed == input.len);
    assert(request.method == HttpMethod.Post);
    assert(request.target == "/submit");
    assert(request.version == HttpVersion.Http11);
    assert(request.body == "hello");
    assert(get_header(request.headers, "Content-Length") == "5");
    assert(get_header(request.headers, "content-type") == "text/plain");
}

fn test_binary_body() {
    var input: u8[>..] = [];
    input.append("POST /bin HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\n");
    input.push(0);
    input.push(255);
    input.push(65);

    var request = empty_request();
    let result = parse_request(input, request);

    assert(result.status == ParseStatus.Ok);
    assert(result.consumed == input.len);
    assert(request.body.len == 3);
    assert(request.body[0] == 0);
    assert(request.body[1] == 255);
    assert(request.body[2] == 65);
}

fn test_multiple_headers_and_ows() {
    let input = "GET / HTTP/1.1\r\nHost: localhost \r\nAccept: application/json\r\nX-Custom-Header:\t value \t\r\nX-Empty:\r\n\r\n";
    var request = empty_request();
    let result = parse_request(input, request);

    assert(result.status == ParseStatus.Ok);
    assert(result.consumed == input.len);
    assert(request.headers.len == 4);
    assert(get_header(request.headers, "Host") == "localhost");
    assert(get_header(request.headers, "Accept") == "application/json");
    assert(get_header(request.headers, "X-Custom-Header") == "value");
    assert(has_header(request.headers, "X-Empty"));
    assert(get_header(request.headers, "X-Empty").len == 0);

    var seen_custom = false;
    var seen_empty = false;
    for header in request.headers {
        if header.name == "X-Custom-Header" {
            seen_custom = true;
            assert(header.value == "value");
        }
        if header.name == "X-Empty" {
            seen_empty = true;
            assert(header.value.len == 0);
        }
    }
    assert(seen_custom);
    assert(seen_empty);
}

fn test_case_insensitive_headers() {
    let input = "GET / HTTP/1.1\r\nhOsT: localhost\r\nX-CaSe: Value\r\n\r\n";
    var request = empty_request();
    let result = parse_request(input, request);

    assert(result.status == ParseStatus.Ok);
    assert(has_header(request.headers, "HOST"));
    assert(get_header(request.headers, "host") == "localhost");
    assert(get_header(request.headers, "x-case") == "Value");

    var seen_host_name = false;
    for header in request.headers {
        if header.name == "hOsT" {
            seen_host_name = true;
        }
    }
    assert(seen_host_name);
}

fn test_duplicate_ordinary_headers() {
    let input = "GET / HTTP/1.1\r\nHost: localhost\r\nX-Dup: one\r\nx-dup: two\r\n\r\n";
    var request = empty_request();
    let result = parse_request(input, request);

    assert(result.status == ParseStatus.Ok);
    assert(request.headers.len == 3);
    assert(get_header(request.headers, "X-Dup") == "one");

    var count = 0;
    for header in request.headers {
        if header_name_equals(header.name, "X-Dup") {
            count += 1;
            if count == 1 {
                assert(header.value == "one");
            } else {
                assert(header.value == "two");
            }
        }
    }
    assert(count == 2);
}

fn test_duplicate_identical_content_length() {
    let input = "POST /dup HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\ncontent-length: 5\r\n\r\nhello";
    var request = empty_request();
    let result = parse_request(input, request);

    assert(result.status == ParseStatus.Ok);
    assert(result.consumed == input.len);
    assert(request.body == "hello");
    assert(request.headers.len == 3);
    assert(get_header(request.headers, "content-length") == "5");
}

fn test_conflicting_content_length() {
    let input = "POST /conflict HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nContent-Length: 6\r\n\r\nhello";
    assert_parse_error(input, ParseError.ConflictingContentLength);
}

fn test_invalid_content_length() {
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: abc\r\n\r\n",
        ParseError.InvalidContentLength
    );
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: -1\r\n\r\n",
        ParseError.InvalidContentLength
    );
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: +5\r\n\r\nhello",
        ParseError.InvalidContentLength
    );
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 5 5\r\n\r\nhello",
        ParseError.InvalidContentLength
    );
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nContent-Length:\r\n\r\n",
        ParseError.InvalidContentLength
    );
}

fn test_content_length_overflow() {
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 999999999999999999999999999999\r\n\r\n",
        ParseError.ContentLengthOverflow
    );
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 9223372036854775808\r\n\r\n",
        ParseError.ContentLengthOverflow
    );
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 9223372036854775807\r\n\r\n",
        ParseError.BodyTooLarge
    );
}

fn test_missing_host() {
    assert_parse_error(
        "GET / HTTP/1.1\r\nAccept: */*\r\n\r\n",
        ParseError.MissingHost
    );
}

fn test_host_duplicate_and_empty() {
    assert_parse_error(
        "GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n",
        ParseError.DuplicateHost
    );
    assert_parse_error(
        "GET / HTTP/1.1\r\nHost:\r\n\r\n",
        ParseError.InvalidHost
    );
}

fn test_unsupported_transfer_encoding() {
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n",
        ParseError.UnsupportedTransferEncoding
    );
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: gzip\r\n\r\n",
        ParseError.UnsupportedTransferEncoding
    );
}

fn test_content_length_plus_transfer_encoding() {
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\nhello",
        ParseError.ConflictingFraming
    );
    assert_parse_error(
        "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nContent-Length: 5\r\n\r\nhello",
        ParseError.ConflictingFraming
    );
}

fn test_invalid_header_names() {
    assert_parse_error(
        "GET / HTTP/1.1\r\nHost: x\r\nBad Header: value\r\n\r\n",
        ParseError.InvalidHeaderName
    );
    assert_parse_error(
        "GET / HTTP/1.1\r\nHost: x\r\nBad@Header: value\r\n\r\n",
        ParseError.InvalidHeaderName
    );
    assert_parse_error(
        "GET / HTTP/1.1\r\nHost: x\r\n: value\r\n\r\n",
        ParseError.InvalidHeaderName
    );
    assert_parse_error(
        "GET / HTTP/1.1\r\nHost: x\r\nNoColon\r\n\r\n",
        ParseError.MalformedHeader
    );
    assert_parse_error(
        "GET / HTTP/1.1\r\nHost: x\r\n folded: value\r\n\r\n",
        ParseError.MalformedHeader
    );
}

fn test_prohibited_header_value_line_breaks() {
    assert_parse_error(
        "GET / HTTP/1.1\r\nHost: x\r\nX-Test: a\nb\r\n\r\n",
        ParseError.MalformedLineEnding
    );
    assert_parse_error(
        "GET / HTTP/1.1\r\nHost: x\r\nX-Test: a\rb\r\n\r\n",
        ParseError.MalformedLineEnding
    );
    assert_parse_error(
        "GET / HTTP/1.1\r\nHost: x\r\nX-Test: a\r\n b\r\n\r\n",
        ParseError.MalformedHeader
    );
}

fn test_malformed_request_line() {
    assert_parse_error(
        "GET /users\r\nHost: x\r\n\r\n",
        ParseError.MalformedRequestLine
    );
    assert_parse_error(
        "GET  /users HTTP/1.1\r\nHost: x\r\n\r\n",
        ParseError.MalformedRequestLine
    );
    assert_parse_error(
        "GET /users HTTP/1.1 extra\r\nHost: x\r\n\r\n",
        ParseError.MalformedRequestLine
    );
    assert_parse_error(
        " / HTTP/1.1\r\nHost: x\r\n\r\n",
        ParseError.MalformedRequestLine
    );
    assert_parse_error(
        "GET / HTTP/1.1\nHost: x\r\n\r\n",
        ParseError.MalformedLineEnding
    );
}

fn test_unsupported_method() {
    assert_parse_error(
        "BREW / HTTP/1.1\r\nHost: x\r\n\r\n",
        ParseError.UnsupportedMethod
    );
    assert_parse_error(
        "get / HTTP/1.1\r\nHost: x\r\n\r\n",
        ParseError.UnsupportedMethod
    );
}

fn test_unsupported_version() {
    assert_parse_error(
        "GET / HTTP/2.0\r\nHost: x\r\n\r\n",
        ParseError.UnsupportedVersion
    );
    assert_parse_error(
        "GET / HTTP/0.9\r\nHost: x\r\n\r\n",
        ParseError.UnsupportedVersion
    );
    assert_parse_error(
        "GET / http/1.1\r\nHost: x\r\n\r\n",
        ParseError.UnsupportedVersion
    );
}

fn test_oversized_target() {
    var oversized: u8[>..] = [];
    oversized.append("GET /");
    for i in MAX_HTTP_TARGET_LEN {
        oversized.push(97);
    }
    oversized.append(" HTTP/1.1\r\nHost: x\r\n\r\n");
    assert_parse_error(oversized, ParseError.TargetTooLong);

    var max_target: u8[>..] = [];
    max_target.append("GET /");
    for i in MAX_HTTP_TARGET_LEN - 1 {
        max_target.push(97);
    }
    max_target.append(" HTTP/1.1\r\nHost: x\r\n\r\n");

    var request = empty_request();
    let result = parse_request(max_target, request);
    assert(result.status == ParseStatus.Ok);
    assert(result.consumed == max_target.len);
    assert(request.target.len == MAX_HTTP_TARGET_LEN);
}

fn test_oversized_body() {
    assert_parse_error(
        "POST /big HTTP/1.1\r\nHost: x\r\nContent-Length: 8193\r\n\r\n",
        ParseError.BodyTooLarge
    );

    var max_body: u8[>..] = [];
    max_body.append("POST /max HTTP/1.1\r\nHost: x\r\nContent-Length: 8192\r\n\r\n");
    for i in MAX_HTTP_BODY_LEN {
        max_body.push(65);
    }

    var request = empty_request();
    let result = parse_request(max_body, request);
    assert(result.status == ParseStatus.Ok);
    assert(result.consumed == max_body.len);
    assert(request.body.len == MAX_HTTP_BODY_LEN);
}

fn test_incomplete_request_line() {
    assert_incomplete("");
    assert_incomplete("GET");
    assert_incomplete("GET /users HTTP/1.1");
    assert_incomplete("GET /users HTTP/1.1\r");
}

fn test_incomplete_headers() {
    assert_incomplete("GET / HTTP/1.1\r\n");
    assert_incomplete("GET / HTTP/1.1\r\nHost: x");
    assert_incomplete("GET / HTTP/1.1\r\nHost: x\r\n");
    assert_incomplete("GET / HTTP/1.1\r\nHost: x\r");
    assert_incomplete("GET / HTTP/1.1\r\nHost: x\r\n\r");
}

fn test_incomplete_body() {
    assert_incomplete("POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhel");
    assert_incomplete("POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\n");
}

fn test_extra_bytes_after_request() {
    let first = "GET /one HTTP/1.1\r\nHost: a\r\n\r\n";
    let second = "GET /two HTTP/1.1\r\nHost: b\r\n\r\n";

    var input: u8[>..] = [];
    input.append(first);
    input.append(second);

    var request = empty_request();
    let result = parse_request(input, request);

    assert(result.status == ParseStatus.Ok);
    assert(result.consumed == first.len);
    assert(request.target == "/one");
    assert(get_header(request.headers, "Host") == "a");

    var next_request = empty_request();
    let next_result = parse_request(input[result.consumed..input.len], next_request);
    assert(next_result.status == ParseStatus.Ok);
    assert(next_result.consumed == second.len);
    assert(next_request.target == "/two");
    assert(get_header(next_request.headers, "Host") == "b");

    let with_body = "POST /body HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhelloNEXT";
    var body_request = empty_request();
    let body_result = parse_request(with_body, body_request);
    assert(body_result.status == ParseStatus.Ok);
    assert(body_request.body == "hello");
    assert(body_result.consumed == with_body.len - 4);
}

fn test_all_methods() {
    var request = empty_request();
    assert(parse_request("GET / HTTP/1.1\r\nHost: x\r\n\r\n", request).status == ParseStatus.Ok);
    assert(request.method == HttpMethod.Get);
    assert(parse_request("HEAD / HTTP/1.1\r\nHost: x\r\n\r\n", request).status == ParseStatus.Ok);
    assert(request.method == HttpMethod.Head);
    assert(parse_request("POST / HTTP/1.1\r\nHost: x\r\n\r\n", request).status == ParseStatus.Ok);
    assert(request.method == HttpMethod.Post);
    assert(parse_request("PUT / HTTP/1.1\r\nHost: x\r\n\r\n", request).status == ParseStatus.Ok);
    assert(request.method == HttpMethod.Put);
    assert(parse_request("DELETE / HTTP/1.1\r\nHost: x\r\n\r\n", request).status == ParseStatus.Ok);
    assert(request.method == HttpMethod.Delete);
    assert(parse_request("CONNECT example.com:443 HTTP/1.1\r\nHost: example.com\r\n\r\n", request).status == ParseStatus.Ok);
    assert(request.method == HttpMethod.Connect);
    assert(parse_request("OPTIONS * HTTP/1.1\r\nHost: x\r\n\r\n", request).status == ParseStatus.Ok);
    assert(request.method == HttpMethod.Options);
    assert(parse_request("TRACE / HTTP/1.1\r\nHost: x\r\n\r\n", request).status == ParseStatus.Ok);
    assert(request.method == HttpMethod.Trace);
    assert(parse_request("PATCH / HTTP/1.1\r\nHost: x\r\n\r\n", request).status == ParseStatus.Ok);
    assert(request.method == HttpMethod.Patch);
}

fn test_header_count_within_server_budget() {
    var input: u8[>..] = [];
    input.append("GET /many HTTP/1.1\r\nHost: localhost\r\n");
    for i in 128 {
        input.append("X-Repeat: 0123456789abcdef0123456789abcdef\r\n");
    }
    input.append("\r\n");
    assert(input.len > 4096);

    var request = empty_request();
    let result = parse_request(input, request);
    assert(result.status == ParseStatus.Ok);
    assert(result.consumed == input.len);
    assert(request.headers.len == 129);
    assert(get_header(request.headers, "X-Repeat") == "0123456789abcdef0123456789abcdef");
    assert(get_header(request.headers, "Host") == "localhost");
}

fn main() {
    test_basic_get();
    test_http_10();
    test_post_with_content_length();
    test_binary_body();
    test_multiple_headers_and_ows();
    test_case_insensitive_headers();
    test_duplicate_ordinary_headers();
    test_duplicate_identical_content_length();
    test_conflicting_content_length();
    test_invalid_content_length();
    test_content_length_overflow();
    test_missing_host();
    test_host_duplicate_and_empty();
    test_unsupported_transfer_encoding();
    test_content_length_plus_transfer_encoding();
    test_invalid_header_names();
    test_prohibited_header_value_line_breaks();
    test_malformed_request_line();
    test_unsupported_method();
    test_unsupported_version();
    test_oversized_target();
    test_oversized_body();
    test_incomplete_request_line();
    test_incomplete_headers();
    test_incomplete_body();
    test_extra_bytes_after_request();
    test_header_count_within_server_budget();
    test_all_methods();
    print("All HTTP parser tests passed");
}
