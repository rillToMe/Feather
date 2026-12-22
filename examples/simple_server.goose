import feather from "../src";
import os;
import std;

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Hello from simple_server!");
}

fn GreetHandler(req: feather::Request&, res: feather::Response&) {
    var body: u8[..128] = [];
    body.append("Hello, ");
    body.append(req.param("name"));
    body.append("!");
    res.status(200);
    res.content_type("text/plain");
    res.send(body);
}

fn EchoHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("application/octet-stream");
    res.send(req.body());
}

fn main() {
    var requested_port: i64 = 8080;
    if arg_count() > 1 {
        var port_text: u8[>..] = [];
        arg(1, port_text);
        let parsed, ok = parse_int(port_text);
        if !ok || parsed < 0 || parsed > 65535 {
            print("Usage: simple_server [port]\n");
            return;
        }
        requested_port = parsed;
    }

    let app = feather::create();
    app.get("/", HomeHandler);
    app.get("/hello/:name", GreetHandler);
    app.post("/echo", EchoHandler);

    print("simple_server listening on http://127.0.0.1:", requested_port, "\n");
    flush_stdout();
    app.listen(requested_port as i32);
}
