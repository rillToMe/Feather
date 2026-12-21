import feather from "../src";

fn main() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "Content-Type", "application/json");

    print("Exact: ", has_header(headers, "Content-Type"));
    print("Lowercase: ", has_header(headers, "content-type"));
    print("Uppercase: ", has_header(headers, "CONTENT-TYPE"));
    print("Missing: ", has_header(headers, "Authorization"));

    print("Lookup lowercase: ", get_header(headers, "content-type"));
}
