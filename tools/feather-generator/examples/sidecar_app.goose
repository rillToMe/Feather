import feather from "../../../src";

extern fn feather_sidecar_value() -> i64;

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("sidecar");
}

fn main() {
    let app = feather::create();

    app.get("/", HomeHandler);

    print(feather_sidecar_value(), " ", app.routes.len, "\n");
}
