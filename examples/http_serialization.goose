import feather from "../src";

fn main() {
    var request = HttpRequest {
        method: HttpMethod.Get,
        target: "/users",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };

    add_header(request.headers, "Host", "localhost");
    add_header(request.headers, "Accept", "application/json");

    var request_bytes: u8[..256] = [];
    if !serialize_request(request, request_bytes) {
        print("Request buffer too small");
        return;
    }
    print(request_bytes);

    var response = new_response(200);
    set_header(response, "Content-Type", "text/plain");
    set_body(response, "Hello");

    var response_bytes: u8[..256] = [];
    if !serialize_response(response, response_bytes) {
        print("Response buffer too small");
        return;
    }
    print(response_bytes);
}
