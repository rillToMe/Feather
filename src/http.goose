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

enum HttpHeaderError {
    Ok,
    InvalidName,
    InvalidValue
}

enum SerializeError {
    Ok,
    BufferTooSmall,
    InvalidHeader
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

enum ParseStatus {
    Ok,
    Incomplete,
    Error
}

enum ParseError {
    NoError,
    MalformedLineEnding,
    MalformedRequestLine,
    UnsupportedMethod,
    UnsupportedVersion,
    TargetTooLong,
    MalformedHeader,
    InvalidHeaderName,
    InvalidHeaderValue,
    MissingHost,
    DuplicateHost,
    InvalidHost,
    InvalidContentLength,
    ContentLengthOverflow,
    ConflictingContentLength,
    BodyTooLarge,
    UnsupportedTransferEncoding,
    ConflictingFraming
}

struct ParseResult {
    status: ParseStatus,
    error: ParseError,
    consumed: i64
}

enum HttpLineStatus {
    Ok,
    Incomplete,
    Malformed
}

struct HttpLineScan {
    status: HttpLineStatus,
    line_end: i64,
    next: i64
}

struct HttpMethodParse {
    status: ParseStatus,
    error: ParseError,
    method: HttpMethod
}

struct HttpRequestLineParse {
    status: ParseStatus,
    error: ParseError,
    method: HttpMethod,
    version: HttpVersion,
    target_start: i64,
    target_end: i64,
    next: i64
}

struct HttpContentLengthParse {
    status: ParseStatus,
    error: ParseError,
    value: i64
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

fn validate_header_name(name: const u8[:]) -> HttpHeaderError {
    if name.len == 0 {
        return HttpHeaderError.InvalidName;
    }

    var i = 0;
    while i < name.len {
        if !http_is_token_char(name[i]) {
            return HttpHeaderError.InvalidName;
        }
        i += 1;
    }

    return HttpHeaderError.Ok;
}

fn validate_header_value(value: const u8[:]) -> HttpHeaderError {
    var i = 0;
    while i < value.len {
        if !http_is_valid_value_byte(value[i]) {
            return HttpHeaderError.InvalidValue;
        }
        i += 1;
    }

    return HttpHeaderError.Ok;
}

fn validate_header(name: const u8[:], value: const u8[:]) -> HttpHeaderError {
    let name_error = validate_header_name(name);
    if name_error != HttpHeaderError.Ok {
        return name_error;
    }

    return validate_header_value(value);
}

fn validate_headers(headers: const HttpHeader[>..]&) -> HttpHeaderError {
    for header in headers {
        let error = validate_header(header.name, header.value);
        if error != HttpHeaderError.Ok {
            return error;
        }
    }

    return HttpHeaderError.Ok;
}

fn validate_response_headers(response: const HttpResponse&) -> HttpHeaderError {
    return validate_headers(response.headers);
}

fn add_header(
    headers: HttpHeader[>..]&,
    name: const u8[:],
    value: const u8[:]
) -> HttpHeaderError {
    let error = validate_header(name, value);
    if error != HttpHeaderError.Ok {
        return error;
    }

    headers.push(HttpHeader {
        name: str(name),
        value: str(value)
    });
    return HttpHeaderError.Ok;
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
) -> HttpHeaderError {
    let error = validate_header(name, value);
    if error != HttpHeaderError.Ok {
        return error;
    }

    remove_header(response.headers, name);
    add_header(response.headers, name, value);
    return HttpHeaderError.Ok;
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
    if validate_headers(request.headers) != HttpHeaderError.Ok {
        return false;
    }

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
    if validate_response_headers(response) != HttpHeaderError.Ok {
        return false;
    }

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

fn serialize_request_checked<B>(
    request: const HttpRequest&,
    out: B&
) -> SerializeError {
    if validate_headers(request.headers) != HttpHeaderError.Ok {
        return SerializeError.InvalidHeader;
    }
    if !serialize_request(request, out) {
        return SerializeError.BufferTooSmall;
    }
    return SerializeError.Ok;
}

fn serialize_response_checked<B>(
    response: const HttpResponse&,
    out: B&
) -> SerializeError {
    return serialize_response_checked(response, HttpMethod.Get, HttpVersion.Http11, out);
}

fn serialize_response_checked<B>(
    response: const HttpResponse&,
    version: HttpVersion,
    out: B&
) -> SerializeError {
    return serialize_response_checked(response, HttpMethod.Get, version, out);
}

fn serialize_response_checked<B>(
    response: const HttpResponse&,
    method: HttpMethod,
    out: B&
) -> SerializeError {
    return serialize_response_checked(response, method, HttpVersion.Http11, out);
}

fn serialize_response_checked<B>(
    response: const HttpResponse&,
    method: HttpMethod,
    version: HttpVersion,
    out: B&
) -> SerializeError {
    if validate_response_headers(response) != HttpHeaderError.Ok {
        return SerializeError.InvalidHeader;
    }
    if !serialize_response(response, method, version, out) {
        return SerializeError.BufferTooSmall;
    }
    return SerializeError.Ok;
}

fn http_parse_result(status: ParseStatus, error: ParseError, consumed: i64) -> ParseResult {
    return ParseResult {
        status: status,
        error: error,
        consumed: consumed
    };
}

fn http_parse_ok(consumed: i64) -> ParseResult {
    return http_parse_result(ParseStatus.Ok, ParseError.NoError, consumed);
}

fn http_parse_incomplete() -> ParseResult {
    return http_parse_result(ParseStatus.Incomplete, ParseError.NoError, 0);
}

fn http_parse_error(error: ParseError) -> ParseResult {
    return http_parse_result(ParseStatus.Error, error, 0);
}

fn http_is_ows(c: u8) -> bool {
    return c == 32 || c == 9;
}

fn http_is_token_char(c: u8) -> bool {
    if c >= 48 && c <= 57 {
        return true;
    }
    if c >= 65 && c <= 90 {
        return true;
    }
    if c >= 97 && c <= 122 {
        return true;
    }
    if c == 33 || c == 35 || c == 36 || c == 37 || c == 38 || c == 39 {
        return true;
    }
    if c == 42 || c == 43 || c == 45 || c == 46 || c == 94 || c == 95 || c == 96 {
        return true;
    }
    if c == 123 || c == 124 || c == 125 || c == 126 {
        return true;
    }
    return false;
}

fn http_is_valid_value_byte(c: u8) -> bool {
    if c == 9 {
        return true;
    }
    if c >= 32 && c <= 126 {
        return true;
    }
    return c >= 128;
}

fn http_scan_line(input: const u8[:], start: i64) -> HttpLineScan {
    var i = start;
    while i < input.len {
        let c = input[i];
        if c == 13 {
            if i + 1 >= input.len {
                return HttpLineScan {
                    status: HttpLineStatus.Incomplete,
                    line_end: 0,
                    next: 0
                };
            }
            if input[i + 1] == 10 {
                return HttpLineScan {
                    status: HttpLineStatus.Ok,
                    line_end: i,
                    next: i + 2
                };
            }
            return HttpLineScan {
                status: HttpLineStatus.Malformed,
                line_end: 0,
                next: 0
            };
        }
        if c == 10 {
            return HttpLineScan {
                status: HttpLineStatus.Malformed,
                line_end: 0,
                next: 0
            };
        }
        i += 1;
    }
    return HttpLineScan {
        status: HttpLineStatus.Incomplete,
        line_end: 0,
        next: 0
    };
}

fn http_method_parse_error(error: ParseError) -> HttpMethodParse {
    return HttpMethodParse {
        status: ParseStatus.Error,
        error: error,
        method: HttpMethod.Get
    };
}

fn http_method_parse_ok(method: HttpMethod) -> HttpMethodParse {
    return HttpMethodParse {
        status: ParseStatus.Ok,
        error: ParseError.NoError,
        method: method
    };
}

fn http_parse_method(token: const u8[:]) -> HttpMethodParse {
    if token.len == 0 {
        return http_method_parse_error(ParseError.MalformedRequestLine);
    }

    var i = 0;
    while i < token.len {
        if !http_is_token_char(token[i]) {
            return http_method_parse_error(ParseError.MalformedRequestLine);
        }
        i += 1;
    }

    if token == "GET" {
        return http_method_parse_ok(HttpMethod.Get);
    }
    if token == "HEAD" {
        return http_method_parse_ok(HttpMethod.Head);
    }
    if token == "POST" {
        return http_method_parse_ok(HttpMethod.Post);
    }
    if token == "PUT" {
        return http_method_parse_ok(HttpMethod.Put);
    }
    if token == "DELETE" {
        return http_method_parse_ok(HttpMethod.Delete);
    }
    if token == "CONNECT" {
        return http_method_parse_ok(HttpMethod.Connect);
    }
    if token == "OPTIONS" {
        return http_method_parse_ok(HttpMethod.Options);
    }
    if token == "TRACE" {
        return http_method_parse_ok(HttpMethod.Trace);
    }
    if token == "PATCH" {
        return http_method_parse_ok(HttpMethod.Patch);
    }
    return http_method_parse_error(ParseError.UnsupportedMethod);
}

fn http_request_line_error(error: ParseError) -> HttpRequestLineParse {
    return HttpRequestLineParse {
        status: ParseStatus.Error,
        error: error,
        method: HttpMethod.Get,
        version: HttpVersion.Http11,
        target_start: 0,
        target_end: 0,
        next: 0
    };
}

fn http_request_line_incomplete() -> HttpRequestLineParse {
    return HttpRequestLineParse {
        status: ParseStatus.Incomplete,
        error: ParseError.NoError,
        method: HttpMethod.Get,
        version: HttpVersion.Http11,
        target_start: 0,
        target_end: 0,
        next: 0
    };
}

fn http_parse_request_line(input: const u8[:]) -> HttpRequestLineParse {
    let scan = http_scan_line(input, 0);
    if scan.status == HttpLineStatus.Incomplete {
        return http_request_line_incomplete();
    }
    if scan.status == HttpLineStatus.Malformed {
        return http_request_line_error(ParseError.MalformedLineEnding);
    }

    let line_end = scan.line_end;
    if line_end == 0 {
        return http_request_line_error(ParseError.MalformedRequestLine);
    }

    var first = -1;
    var second = -1;
    var third = -1;
    var i = 0;
    while i < line_end {
        if input[i] == 32 {
            if first < 0 {
                first = i;
            } else if second < 0 {
                second = i;
            } else if third < 0 {
                third = i;
            }
        }
        i += 1;
    }

    if first <= 0 {
        return http_request_line_error(ParseError.MalformedRequestLine);
    }
    if second <= first + 1 {
        return http_request_line_error(ParseError.MalformedRequestLine);
    }
    if third >= 0 {
        return http_request_line_error(ParseError.MalformedRequestLine);
    }

    let method_token = input[0..first];
    let method_parse = http_parse_method(method_token);
    if method_parse.status != ParseStatus.Ok {
        return http_request_line_error(method_parse.error);
    }

    let target_start = first + 1;
    let target_end = second;
    let target_len = target_end - target_start;
    if target_len > MAX_HTTP_TARGET_LEN {
        return http_request_line_error(ParseError.TargetTooLong);
    }

    var ti = target_start;
    while ti < target_end {
        let c = input[ti];
        if c < 33 || c > 126 {
            return http_request_line_error(ParseError.MalformedRequestLine);
        }
        ti += 1;
    }

    let version_start = second + 1;
    if version_start >= line_end {
        return http_request_line_error(ParseError.MalformedRequestLine);
    }

    let version_token = input[version_start..line_end];
    var version = HttpVersion.Http11;
    if version_token == "HTTP/1.1" {
        version = HttpVersion.Http11;
    } else if version_token == "HTTP/1.0" {
        version = HttpVersion.Http10;
    } else {
        return http_request_line_error(ParseError.UnsupportedVersion);
    }

    return HttpRequestLineParse {
        status: ParseStatus.Ok,
        error: ParseError.NoError,
        method: method_parse.method,
        version: version,
        target_start: target_start,
        target_end: target_end,
        next: scan.next
    };
}

fn http_parse_content_length(value: const u8[:]) -> HttpContentLengthParse {
    if value.len == 0 {
        return HttpContentLengthParse {
            status: ParseStatus.Error,
            error: ParseError.InvalidContentLength,
            value: 0
        };
    }

    var result: i64 = 0;
    var i = 0;
    while i < value.len {
        let c = value[i];
        if c < 48 || c > 57 {
            return HttpContentLengthParse {
                status: ParseStatus.Error,
                error: ParseError.InvalidContentLength,
                value: 0
            };
        }

        let digit = (c - 48) as i64;
        if result > 922337203685477580 || (result == 922337203685477580 && digit > 7) {
            return HttpContentLengthParse {
                status: ParseStatus.Error,
                error: ParseError.ContentLengthOverflow,
                value: 0
            };
        }

        result = result * 10 + digit;
        i += 1;
    }

    return HttpContentLengthParse {
        status: ParseStatus.Ok,
        error: ParseError.NoError,
        value: result
    };
}

fn parse_request(input: const u8[:], request: HttpRequest&) -> ParseResult {
    let line = http_parse_request_line(input);
    if line.status != ParseStatus.Ok {
        return http_parse_result(line.status, line.error, 0);
    }

    let target_len = line.target_end - line.target_start;
    if target_len > MAX_HTTP_TARGET_LEN {
        return http_parse_error(ParseError.TargetTooLong);
    }

    var parsed = HttpRequest {
        method: line.method,
        target: "",
        version: line.version,
        body: "",
        headers: []
    };
    parsed.target.append(input[line.target_start..line.target_end]);

    var pos = line.next;
    var content_length: i64 = 0;
    var have_content_length = false;
    var have_transfer_encoding = false;
    var host_count = 0;
    var done = false;

    while !done {
        let scan = http_scan_line(input, pos);
        if scan.status == HttpLineStatus.Incomplete {
            return http_parse_incomplete();
        }
        if scan.status == HttpLineStatus.Malformed {
            return http_parse_error(ParseError.MalformedLineEnding);
        }

        let line_end = scan.line_end;
        if line_end == pos {
            pos = scan.next;
            done = true;
            continue;
        }

        var colon = -1;
        var i = pos;
        while i < line_end && colon < 0 {
            if input[i] == 58 {
                colon = i;
            }
            i += 1;
        }

        if colon < 0 {
            return http_parse_error(ParseError.MalformedHeader);
        }
        if input[pos] == 32 || input[pos] == 9 {
            return http_parse_error(ParseError.MalformedHeader);
        }

        let name_start = pos;
        let name_end = colon;
        if name_end == name_start {
            return http_parse_error(ParseError.InvalidHeaderName);
        }

        var ni = name_start;
        while ni < name_end {
            if !http_is_token_char(input[ni]) {
                return http_parse_error(ParseError.InvalidHeaderName);
            }
            ni += 1;
        }

        var value_start = colon + 1;
        while value_start < line_end && http_is_ows(input[value_start]) {
            value_start += 1;
        }

        var value_end = line_end;
        while value_end > value_start && http_is_ows(input[value_end - 1]) {
            value_end -= 1;
        }

        var vi = value_start;
        while vi < value_end {
            if !http_is_valid_value_byte(input[vi]) {
                return http_parse_error(ParseError.InvalidHeaderValue);
            }
            vi += 1;
        }

        let name = input[name_start..name_end];
        let value = input[value_start..value_end];

        if header_name_equals(name, "Content-Length") {
            let cl = http_parse_content_length(value);
            if cl.status != ParseStatus.Ok {
                return http_parse_result(cl.status, cl.error, 0);
            }
            if have_content_length {
                if cl.value != content_length {
                    return http_parse_error(ParseError.ConflictingContentLength);
                }
            } else {
                content_length = cl.value;
                have_content_length = true;
            }
            if cl.value > MAX_HTTP_BODY_LEN {
                return http_parse_error(ParseError.BodyTooLarge);
            }
        } else if header_name_equals(name, "Transfer-Encoding") {
            have_transfer_encoding = true;
        } else if header_name_equals(name, "Host") {
            if value.len == 0 {
                return http_parse_error(ParseError.InvalidHost);
            }
            host_count += 1;
            if host_count > 1 {
                return http_parse_error(ParseError.DuplicateHost);
            }
        }

        add_header(parsed.headers, name, value);
        pos = scan.next;
    }

    if have_transfer_encoding && have_content_length {
        return http_parse_error(ParseError.ConflictingFraming);
    }
    if have_transfer_encoding {
        return http_parse_error(ParseError.UnsupportedTransferEncoding);
    }
    if line.version == HttpVersion.Http11 && host_count == 0 {
        return http_parse_error(ParseError.MissingHost);
    }

    if content_length > MAX_HTTP_BODY_LEN || content_length > parsed.body.cap {
        return http_parse_error(ParseError.BodyTooLarge);
    }

    let available = input.len - pos;
    if available < content_length {
        return http_parse_incomplete();
    }

    let body_end = pos + content_length;
    if content_length > 0 {
        parsed.body.append(input[pos..body_end]);
    }

    request = copy(parsed);
    return http_parse_ok(body_end);
}
