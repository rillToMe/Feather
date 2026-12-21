import feather from "../src";

fn main() {
    var response = new_response(200);

    set_header(response, "Content-Type", "application/json");
    set_body(response, "{\"message\":\"Hello Feather\"}");

    print("Status: ", response.status);
    print("Body: ", response.body);
    print("Content-Type: ", get_header(response.headers, "Content-Type"));

    set_status(response, 201);
    set_body(response, "{\"message\":\"Updated\"}");
    set_header(response, "X-Version", "2");

    print("Updated Status: ", response.status);
    print("Updated Body: ", response.body);
    print("X-Version: ", get_header(response.headers, "x-version"));
    print("Header count: ", response.headers.len);
}
