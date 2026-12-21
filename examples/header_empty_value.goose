import feather from "../src";

fn main() {
    var headers: HttpHeader[>..] = [];

    add_header(headers, "X-Empty", "");

    print("Has empty header: ", has_header(headers, "x-empty"));
    print("Has missing header: ", has_header(headers, "X-Missing"));
    print("Empty value length: ", get_header(headers, "X-Empty").len);
    print("Missing value length: ", get_header(headers, "X-Missing").len);
}
