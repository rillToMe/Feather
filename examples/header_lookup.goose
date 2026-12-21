import feather from "../src";

fn main() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "Content-Type", "application/json");
    add_header(headers, "Authorization", "Bearer test-token");
    add_header(headers, "Accept", "application/json");

    let content_type = get_header(headers, "Content-Type");
    let authorization = get_header(headers, "Authorization");
    let missing = get_header(headers, "X-Custom");

    print("Content-Type: ", content_type);
    print("Authorization: ", authorization);
    print("Missing: '", missing, "'");
}
