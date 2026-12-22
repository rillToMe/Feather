import feather from "../../../src";

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.content_type("text/plain");
    res.send("Hello from middleware example");
}

fn LoggerMiddleware(
    phase: MiddlewarePhase,
    request: HttpRequest&,
    response: HttpResponse&
) -> MiddlewareAction {
    if phase == MiddlewarePhase.Before {
        set_header(response, "X-Logged", "yes");
    }
    return MiddlewareAction.Continue;
}

fn main() {
    let app = feather::create();

    app.get("/", HomeHandler);
    app.use(LoggerMiddleware);

    app.listen(3000);
}
