import feather from "../src";
import os;
import std;

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("request_response example");
}

fn GreetHandler(req: feather::Request&, res: feather::Response&) {
    var scratch: QueryParams = QueryParams { items: [] };
    let title = req.query("title", scratch);
    if title.status != QueryParseStatus.Ok {
        res.status(400);
        res.content_type("text/plain");
        res.send("invalid query");
        return;
    }

    var body: u8[..256] = [];
    body.append("Hello, ");
    if title.found && title.has_value {
        body.append(title.value);
        body.push(32);
    }
    body.append(req.param("name"));
    if req.has_header("X-Client") {
        body.append(" [");
        body.append(req.header("X-Client"));
        body.append("]");
    }
    res.status(200);
    res.content_type("text/plain");
    res.send(body);
}

fn SearchHandler(req: feather::Request&, res: feather::Response&) {
    var scratch: QueryParams = QueryParams { items: [] };
    let result = req.query("q", scratch);
    if result.status != QueryParseStatus.Ok {
        res.status(400);
        res.content_type("text/plain");
        res.send("invalid query");
        return;
    }
    if result.found && result.has_value {
        res.status(200);
        res.content_type("text/plain");
        res.send(result.value);
    } else {
        res.status(200);
        res.content_type("text/plain");
        res.send("missing query value");
    }
}

fn EchoHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("application/octet-stream");
    res.send(req.body());
}

fn JsonHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.json("{\"service\":\"request_response\",\"routes\":[\"/\",\"/hello/:name\",\"/search\",\"/echo\",\"/json\"]}");
}

fn main() {
    var requested_port: i64 = 8080;
    if arg_count() > 1 {
        var port_text: u8[>..] = [];
        arg(1, port_text);
        let parsed, ok = parse_int(port_text);
        if !ok || parsed < 0 || parsed > 65535 {
            print("Usage: request_response [port]\n");
            return;
        }
        requested_port = parsed;
    }

    let app = feather::create();
    app.get("/", HomeHandler);
    app.get("/hello/:name", GreetHandler);
    app.get("/search", SearchHandler);
    app.post("/echo", EchoHandler);
    app.get("/json", JsonHandler);

    print("request_response listening on http://127.0.0.1:", requested_port, "\n");
    flush_stdout();
    app.listen(requested_port as i32);
}
