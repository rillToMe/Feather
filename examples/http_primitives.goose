import feather from "../src";

fn main() {
    var request = HttpRequest {
        method: HttpMethod.Get,
        target: "/users",
        version: HttpVersion.Http11,
        headers: [],
        body: ""
    };

    var response = HttpResponse {
        status: 200,
        headers: [],
        body: "Hello from Feather!"
    };

    print("=== HTTP REQUEST ===");
    print("Method: ", request.method);
    print("Target: ", request.target);
    print("Headers: ", request.headers.len);

    print("=== HTTP RESPONSE ===");
    print("Status: ", response.status);
    print("Body: ", response.body);

    print("Is success: ", is_success_status(response.status));
}
