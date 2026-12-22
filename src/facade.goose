import http;
import router;
import json;

namespace feather;

enum ResponseStatusError {
    Ok,
    OutOfRange
}

enum ResponseBodyError {
    Ok,
    TooLarge
}

enum ResponseJsonError {
    Ok,
    TooLarge,
    InvalidJson
}

struct QueryResult {
    status: QueryParseStatus,
    found: bool,
    has_value: bool,
    value: const u8[:]
}

struct Request {
    raw: const HttpRequest&,
    params: const RouteParams&
}

struct Response {
    raw: HttpResponse
}

fn create<H, M>() -> Router<H, M> {
    return new_router<H, M>();
}

fn new_request(raw: const HttpRequest&, params: const RouteParams&) -> Request {
    return Request {
        raw: raw,
        params: params
    };
}

fn new_response(status: i32) -> Response {
    return Response {
        raw: HttpResponse {
            status: status,
            headers: [],
            body: []
        }
    };
}

fn wrap_response(raw: const HttpResponse&) -> Response {
    return Response {
        raw: copy(raw)
    };
}

fn commit_response(facade: const Response&, raw: HttpResponse&) {
    var snapshot = copy(facade.raw);
    raw = copy(snapshot);
}

fn method(request: const Request&) -> HttpMethod {
    return request.raw.method;
}

fn path(request: const Request&) -> const u8[:] {
    var end = request.raw.target.len;
    for i in request.raw.target.len {
        if request.raw.target[i] == 63 {
            end = i;
            break;
        }
    }
    return request.raw.target[0..end];
}

fn param(request: const Request&, name: const u8[:]) -> const u8[:] {
    return get_route_param(request.params, name);
}

fn header(request: const Request&, name: const u8[:]) -> const u8[:] {
    for candidate in request.raw.headers {
        if header_name_equals(candidate.name, name) {
            return candidate.value;
        }
    }
    return "";
}

fn has_header(request: const Request&, name: const u8[:]) -> bool {
    for candidate in request.raw.headers {
        if header_name_equals(candidate.name, name) {
            return true;
        }
    }
    return false;
}

fn body(request: const Request&) -> const u8[:] {
    return request.raw.body;
}

fn query(
    request: const Request&,
    name: const u8[:],
    scratch: QueryParams&
) -> QueryResult {
    let status = parse_query(request.raw.target, scratch);
    if status != QueryParseStatus.Ok {
        return QueryResult {
            status: status,
            found: false,
            has_value: false,
            value: ""
        };
    }

    for i in scratch.items.len {
        if scratch.items[i].name == name {
            return QueryResult {
                status: QueryParseStatus.Ok,
                found: true,
                has_value: scratch.items[i].has_value,
                value: scratch.items[i].value
            };
        }
    }

    return QueryResult {
        status: QueryParseStatus.Ok,
        found: false,
        has_value: false,
        value: ""
    };
}

fn status(response: Response&, code: i32) -> ResponseStatusError {
    if !is_valid_http_status(code) {
        return ResponseStatusError.OutOfRange;
    }
    response.raw.status = code;
    return ResponseStatusError.Ok;
}

fn header(
    response: Response&,
    name: const u8[:],
    value: const u8[:]
) -> HttpHeaderError {
    return set_header(response.raw, name, value);
}

fn content_type(response: Response&, value: const u8[:]) -> HttpHeaderError {
    return set_header(response.raw, "Content-Type", value);
}

fn send(response: Response&, value: const u8[:]) -> ResponseBodyError {
    if !set_body_checked(response.raw, value) {
        return ResponseBodyError.TooLarge;
    }
    return ResponseBodyError.Ok;
}

fn json(response: Response&, value: const u8[:]) -> ResponseJsonError {
    if value.len > MAX_HTTP_BODY_LEN {
        return ResponseJsonError.TooLarge;
    }
    var reader = json::reader(value);
    json::skip(reader);
    if !json::finish(reader) {
        return ResponseJsonError.InvalidJson;
    }
    set_header(response.raw, "Content-Type", "application/json");
    set_body(response.raw, value);
    return ResponseJsonError.Ok;
}
