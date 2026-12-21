import feather from "../src";

fn test_methods_and_versions() {
    assert(HttpMethod.Get != HttpMethod.Post);
    assert(HttpMethod.Get == HttpMethod.Get);
    assert(HttpMethod.Patch != HttpMethod.Put);
    assert(HttpVersion.Http10 != HttpVersion.Http11);
    assert(HttpVersion.Http11 == HttpVersion.Http11);

    var request = HttpRequest {
        method: HttpMethod.Post,
        target: "/submit",
        version: HttpVersion.Http11,
        body: "payload",
        headers: []
    };

    assert(request.method == HttpMethod.Post);
    assert(request.version == HttpVersion.Http11);
    assert(request.target == "/submit");
    assert(request.body == "payload");
    assert(request.headers.len == 0);
}

fn test_requests_and_headers() {
    var request = HttpRequest {
        method: HttpMethod.Get,
        target: "/users",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };

    add_header(request.headers, "Accept", "application/json");
    assert(request.headers.len == 1);
    assert(has_header(request.headers, "accept"));
    assert(get_header(request.headers, "ACCEPT") == "application/json");
    assert(request.target == "/users");
    assert(request.body.len == 0);
}

fn test_response_construction() {
    var response = new_response(200);

    assert(response.status == 200);
    assert(response.body.len == 0);
    assert(response.headers.len == 0);

    var literal = HttpResponse {
        status: 404,
        body: "Not Found",
        headers: []
    };

    assert(literal.status == 404);
    assert(literal.body == "Not Found");
    assert(literal.headers.len == 0);
}

fn test_header_insertion_and_lookup() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "Content-Type", "application/json");
    add_header(headers, "Authorization", "Bearer token");
    add_header(headers, "Accept", "application/json");

    assert(headers.len == 3);
    assert(get_header(headers, "Content-Type") == "application/json");
    assert(get_header(headers, "Authorization") == "Bearer token");
    assert(get_header(headers, "Accept") == "application/json");
}

fn test_header_case_insensitivity() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "Content-Type", "application/json");

    assert(has_header(headers, "Content-Type"));
    assert(has_header(headers, "content-type"));
    assert(has_header(headers, "CONTENT-TYPE"));
    assert(has_header(headers, "cOnTeNt-TyPe"));
    assert(get_header(headers, "content-type") == "application/json");
    assert(get_header(headers, "CONTENT-TYPE") == "application/json");

    remove_header(headers, "cOnTeNt-TyPe");
    assert(!has_header(headers, "Content-Type"));
    assert(headers.len == 0);
}

fn test_missing_and_empty_headers() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "X-Empty", "");

    assert(has_header(headers, "X-Empty"));
    assert(has_header(headers, "x-empty"));
    assert(get_header(headers, "X-Empty").len == 0);

    assert(!has_header(headers, "X-Missing"));
    assert(get_header(headers, "X-Missing").len == 0);
}

fn test_header_removal_and_duplicates() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "X-Dup", "one");
    add_header(headers, "x-dup", "two");
    add_header(headers, "X-Keep", "kept");

    assert(headers.len == 3);
    assert(get_header(headers, "X-DUP") == "one");

    remove_header(headers, "X-DUP");

    assert(headers.len == 1);
    assert(!has_header(headers, "X-Dup"));
    assert(has_header(headers, "x-keep"));
    assert(get_header(headers, "X-Keep") == "kept");

    remove_header(headers, "X-Absent");
    assert(headers.len == 1);
}

fn test_header_lookup_survives_push() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "X-First", "first-value");
    let value = get_header(headers, "X-First");
    add_header(headers, "X-Second", "second-value");

    assert(value == "first-value");
    assert(get_header(headers, "X-First") == "first-value");
    assert(get_header(headers, "X-Second") == "second-value");
}

fn test_response_body_mutation() {
    var response = new_response(200);

    set_body(response, "first");
    assert(response.body == "first");
    assert(response.body.len == 5);

    set_body(response, "a much longer body than before");
    assert(response.body == "a much longer body than before");

    set_body(response, "short");
    assert(response.body == "short");

    set_body(response, "");
    assert(response.body.len == 0);
    assert(response.status == 200);
}

fn test_response_status_mutation() {
    var response = new_response(200);

    set_status(response, 201);
    assert(response.status == 201);

    set_status(response, 404);
    assert(response.status == 404);

    set_status(response, 503);
    assert(response.status == 503);
}

fn test_response_header_set() {
    var response = new_response(200);

    set_header(response, "Content-Type", "text/plain");
    assert(response.headers.len == 1);
    assert(get_header(response.headers, "content-type") == "text/plain");

    set_header(response, "content-type", "application/json");
    assert(response.headers.len == 1);
    assert(get_header(response.headers, "Content-Type") == "application/json");

    add_header(response.headers, "X-Dup", "one");
    add_header(response.headers, "x-dup", "two");
    set_header(response, "X-DUP", "replaced");

    assert(response.headers.len == 2);
    assert(get_header(response.headers, "X-Dup") == "replaced");
    assert(!has_header(response.headers, "X-Missing"));
}

fn test_multiple_response_modifications() {
    var response = new_response(200);

    set_header(response, "Content-Type", "text/plain");
    set_body(response, "v1");
    set_status(response, 201);

    assert(response.status == 201);
    assert(response.body == "v1");
    assert(get_header(response.headers, "content-type") == "text/plain");

    set_body(response, "v2");
    assert(response.status == 201);
    assert(response.body == "v2");
    assert(get_header(response.headers, "content-type") == "text/plain");

    set_header(response, "X-Revision", "2");
    assert(response.body == "v2");
    assert(response.status == 201);
    assert(get_header(response.headers, "X-Revision") == "2");
    assert(response.headers.len == 2);

    set_status(response, 204);
    set_body(response, "");
    set_header(response, "X-Revision", "3");

    assert(response.status == 204);
    assert(response.body.len == 0);
    assert(get_header(response.headers, "X-Revision") == "3");
    assert(response.headers.len == 2);
}

fn test_status_classification() {
    assert(is_informational_status(100));
    assert(is_informational_status(199));
    assert(!is_informational_status(99));
    assert(!is_informational_status(200));

    assert(is_success_status(200));
    assert(is_success_status(299));
    assert(!is_success_status(199));
    assert(!is_success_status(300));

    assert(is_redirect_status(300));
    assert(is_redirect_status(399));
    assert(!is_redirect_status(299));
    assert(!is_redirect_status(400));

    assert(is_client_error_status(400));
    assert(is_client_error_status(499));
    assert(!is_client_error_status(399));
    assert(!is_client_error_status(500));

    assert(is_server_error_status(500));
    assert(is_server_error_status(599));
    assert(!is_server_error_status(499));
    assert(!is_server_error_status(600));
}

fn test_header_validation() {
    assert(validate_header_name("Content-Type") == HttpHeaderError.Ok);
    assert(validate_header_name("X_Token!#$%&'*+-.^_`|~") == HttpHeaderError.Ok);
    assert(validate_header_name("") == HttpHeaderError.InvalidName);
    assert(validate_header_name("Bad Name") == HttpHeaderError.InvalidName);
    assert(validate_header_name("Bad:Name") == HttpHeaderError.InvalidName);
    assert(validate_header_name("Bad\r\nName") == HttpHeaderError.InvalidName);
    assert(validate_header_name("Bad\x00Name") == HttpHeaderError.InvalidName);

    assert(validate_header_value("") == HttpHeaderError.Ok);
    assert(validate_header_value("text/plain; charset=utf-8") == HttpHeaderError.Ok);
    assert(validate_header_value("tab\tvalue") == HttpHeaderError.Ok);
    assert(validate_header_value("bad\rvalue") == HttpHeaderError.InvalidValue);
    assert(validate_header_value("bad\nvalue") == HttpHeaderError.InvalidValue);
    assert(validate_header_value("safe\r\nX-Injected: yes") == HttpHeaderError.InvalidValue);
    assert(validate_header_value("bad\x00value") == HttpHeaderError.InvalidValue);

    var headers: HttpHeader[>..] = [];
    assert(add_header(headers, "X-Good", "value") == HttpHeaderError.Ok);
    assert(headers.len == 1);
    assert(add_header(headers, "Bad Name", "value") == HttpHeaderError.InvalidName);
    assert(headers.len == 1);
    assert(add_header(headers, "X-Good", "bad\r\nvalue") == HttpHeaderError.InvalidValue);
    assert(headers.len == 1);

    var response = new_response(200);
    assert(set_header(response, "X-Keep", "kept") == HttpHeaderError.Ok);
    assert(set_header(response, "Bad Name", "value") == HttpHeaderError.InvalidName);
    assert(set_header(response, "X-Keep", "bad\r\nvalue") == HttpHeaderError.InvalidValue);
    assert(response.headers.len == 1);
    assert(get_header(response.headers, "X-Keep") == "kept");
}

fn main() {
    test_methods_and_versions();
    test_requests_and_headers();
    test_response_construction();
    test_header_insertion_and_lookup();
    test_header_case_insensitivity();
    test_missing_and_empty_headers();
    test_header_removal_and_duplicates();
    test_header_lookup_survives_push();
    test_response_body_mutation();
    test_response_status_mutation();
    test_response_header_set();
    test_multiple_response_modifications();
    test_status_classification();
    test_header_validation();
    print("All HTTP primitive tests passed");
}
