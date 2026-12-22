import feather from "../../../src";

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Hello, World!");
}

fn AboutHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Welcome to Feather!");
}

fn ReuseHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Reused handler");
}

fn main() {
    let app = feather::create();

    app.get("/", HomeHandler);
    app.get("/about", AboutHandler);
    app.get("/reuse-a", ReuseHandler);
    app.get("/reuse-b", ReuseHandler);
    app.head("/health", ReuseHandler);

    app.listen(3000);
}
