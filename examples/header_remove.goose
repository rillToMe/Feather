import feather from "../src";

fn main() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "Content-Type", "application/json");
    add_header(headers, "Authorization", "Bearer token");
    add_header(headers, "Accept", "application/json");

    print("Before: ", headers.len);

    remove_header(headers, "authorization");

    print("After: ", headers.len);
    print("Content-Type exists: ", has_header(headers, "Content-Type"));
    print("Authorization exists: ", has_header(headers, "Authorization"));
    print("Accept exists: ", has_header(headers, "Accept"));
}
