import feather from "../src";

fn main() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "Content-Type", "application/json");
    add_header(headers, "Authorization", "Bearer test-token");
    add_header(headers, "Accept", "application/json");

    print("Header count: ", headers.len);

    for header in headers {
        print(header.name, ": ", header.value);
    }
}
