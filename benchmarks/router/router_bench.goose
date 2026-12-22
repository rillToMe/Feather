import feather from "../../src";
import common from "../common";
import std;
import os;

enum BenchHandler {
    Home,
    Static,
    User,
    Post,
    Search,
    ItemQuery,
    PostOnly
}

enum BenchMiddleware {
    Noop,
    Header
}

fn bench_handler(
    handler:  BenchHandler,
    request:  HttpRequest&,
    params:   const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    if handler == BenchHandler.Home {
        set_body(response, "ok");
        return HandlerResult.Ok;
    }
    if handler == BenchHandler.Static {
        set_body(response, "static");
        return HandlerResult.Ok;
    }
    if handler == BenchHandler.User {
        set_body(response, get_route_param(params, "id"));
        return HandlerResult.Ok;
    }
    if handler == BenchHandler.Post {
        set_body(response, get_route_param(params, "id"));
        response.body.append(":");
        response.body.append(get_route_param(params, "post_id"));
        return HandlerResult.Ok;
    }
    if handler == BenchHandler.Search {
        var query: QueryParams = QueryParams { items: [] };
        if parse_query(request.target, query) != QueryParseStatus.Ok {
            return HandlerResult.Error;
        }
        set_body(response, get_query_param(query, "q"));
        response.body.append(":");
        response.body.append(get_query_param(query, "limit"));
        return HandlerResult.Ok;
    }
    if handler == BenchHandler.ItemQuery {
        var query: QueryParams = QueryParams { items: [] };
        if parse_query(request.target, query) != QueryParseStatus.Ok {
            return HandlerResult.Error;
        }
        set_body(response, get_route_param(params, "id"));
        response.body.append(":");
        response.body.append(get_query_param(query, "sort"));
        return HandlerResult.Ok;
    }
    if handler == BenchHandler.PostOnly {
        set_body(response, "created");
        return HandlerResult.Ok;
    }
    return HandlerResult.Error;
}

fn bench_middleware(
    middleware: BenchMiddleware,
    phase:      MiddlewarePhase,
    request:    HttpRequest&,
    response:   HttpResponse&
) -> MiddlewareAction {
    if middleware == BenchMiddleware.Header {
        if phase == MiddlewarePhase.After {
            set_header(response, "X-Middleware", "ran");
        }
    }
    return MiddlewareAction.Continue;
}

fn percentile_ns(latencies: const i64[2000]&, count: i64, percentile: i64) -> i64 {
    var index = ((count * percentile) + 99) / 100 - 1;
    if index < 0 { index = 0; }
    if index >= count { index = count - 1; }
    return latencies[index];
}

fn make_request(method: HttpMethod, target: const u8[:]) -> HttpRequest {
    var request = HttpRequest {
        method: method,
        target: "",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };
    request.target.append(target);
    add_header(request.headers, "Host", "localhost");
    add_header(request.headers, "Accept", "application/json");
    return request;
}

fn benchmark_dispatch<H, M, HandlerF, MiddlewareF>(
    name: const u8[:],
    router: const Router<H, M>&,
    request: HttpRequest,
    expected_outcome: RouteOutcome,
    expected_status: i32,
    expected_body: const u8[:],
    ops: i64,
    sample_count: i64
) {
    var response = new_response(200);
    let validation_outcome = dispatch_request(router, request, response, HandlerF, MiddlewareF);
    if validation_outcome != expected_outcome ||
       response.status != expected_status ||
       response.body != expected_body {
        print(
            "case validation failed: ", name,
            " outcome=", validation_outcome,
            " status=", response.status,
            " body=", response.body,
            "\n"
        );
        return;
    }

    var checksum: i64 = 0;
    for i in 10000 {
        let outcome = dispatch_request(router, request, response, HandlerF, MiddlewareF);
        checksum += response.body.len + response.headers.len;
        if outcome == RouteOutcome.Handled { checksum += 1; }
    }

    var latencies: i64[2000] = [0; 2000];
    for i in sample_count {
        let started = bench_now_ns();
        let outcome = dispatch_request(router, request, response, HandlerF, MiddlewareF);
        let elapsed = bench_now_ns() - started;
        latencies[i] = elapsed;
        checksum += response.body.len;
        if outcome == RouteOutcome.Handled { checksum += 1; }
    }
    bench_sort_i64(latencies[0], sample_count);
    var latency_sum: i64 = 0;
    for i in sample_count {
        latency_sum += latencies[i];
    }

    var handled: i64 = 0;
    var other_outcomes: i64 = 0;
    let started = bench_now_ns();
    for i in ops {
        let outcome = dispatch_request(router, request, response, HandlerF, MiddlewareF);
        if outcome == RouteOutcome.Handled {
            handled += 1;
        } else {
            other_outcomes += 1;
        }
        checksum += response.body.len + response.headers.len;
    }
    let elapsed_ns = bench_now_ns() - started;
    if checksum == -1 {
        print("unreachable\n");
    }

    let elapsed_f = elapsed_ns as f64;
    let ops_per_sec = (ops as f64) * 1000000000.0 / elapsed_f;
    print(
        "BENCH name=", name,
        " ops=", ops,
        " elapsed_ns=", elapsed_ns,
        " ops_per_sec=", ops_per_sec,
        " handled=", handled,
        " other_outcomes=", other_outcomes,
        " latency_samples=", sample_count,
        " latency_avg_ns=", latency_sum / sample_count,
        " p50_ns=", percentile_ns(latencies, sample_count, 50),
        " p95_ns=", percentile_ns(latencies, sample_count, 95),
        " p99_ns=", percentile_ns(latencies, sample_count, 99),
        "\n"
    );
}

fn main() {
    if arg_count() < 2 {
        print("usage: router_bench <case> [ops] [samples]\n");
        return;
    }
    var case_name: u8[>..] = [];
    arg(1, case_name);
    var ops: i64 = 50000;
    var sample_count: i64 = 2000;
    if arg_count() > 2 {
        var text: u8[>..] = [];
        arg(2, text);
        let parsed, ok = parse_int(text);
        if !ok || parsed <= 0 { print("invalid ops\n"); return; }
        ops = parsed;
    }
    if arg_count() > 3 {
        var text: u8[>..] = [];
        arg(3, text);
        let parsed, ok = parse_int(text);
        if !ok || parsed <= 0 || parsed > 2000 { print("invalid samples\n"); return; }
        sample_count = parsed;
    }

    var router: Router<BenchHandler, BenchMiddleware> = new_router<BenchHandler, BenchMiddleware>();
    assert(router.get("/", BenchHandler.Home) == RouterError.Ok);
    assert(router.get("/static", BenchHandler.Static) == RouterError.Ok);
    assert(router.get("/static/one", BenchHandler.Static) == RouterError.Ok);
    assert(router.get("/static/two", BenchHandler.Static) == RouterError.Ok);
    assert(router.get("/static/three", BenchHandler.Static) == RouterError.Ok);
    assert(router.get("/static/four", BenchHandler.Static) == RouterError.Ok);
    assert(router.get("/static/five", BenchHandler.Static) == RouterError.Ok);
    assert(router.get("/static/six", BenchHandler.Static) == RouterError.Ok);
    assert(router.get("/users/:id", BenchHandler.User) == RouterError.Ok);
    assert(router.get("/users/:id/posts/:post_id", BenchHandler.Post) == RouterError.Ok);
    assert(router.get("/search", BenchHandler.Search) == RouterError.Ok);
    assert(router.get("/items/:id", BenchHandler.ItemQuery) == RouterError.Ok);
    assert(router.post("/only", BenchHandler.PostOnly) == RouterError.Ok);
    assert(router.post("/both", BenchHandler.PostOnly) == RouterError.Ok);
    assert(router.get("/both", BenchHandler.Static) == RouterError.Ok);

    var plain_router: Router<BenchHandler, BenchMiddleware> = new_router<BenchHandler, BenchMiddleware>();
    assert(plain_router.get("/", BenchHandler.Home) == RouterError.Ok);
    assert(plain_router.get("/static", BenchHandler.Static) == RouterError.Ok);
    assert(plain_router.get("/users/:id", BenchHandler.User) == RouterError.Ok);
    assert(plain_router.get("/search", BenchHandler.Search) == RouterError.Ok);
    assert(plain_router.use(BenchMiddleware.Noop) == RouterError.Ok);

    if case_name == "root_static" {
        benchmark_dispatch(
            "router/root_static", plain_router, make_request(HttpMethod.Get, "/"),
            RouteOutcome.Handled, 200, "ok", ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    if case_name == "static_route_table" {
        benchmark_dispatch(
            "router/static_route_table", router, make_request(HttpMethod.Get, "/static/five"),
            RouteOutcome.Handled, 200, "static", ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    if case_name == "param_route" {
        benchmark_dispatch(
            "router/param_route", plain_router, make_request(HttpMethod.Get, "/users/123"),
            RouteOutcome.Handled, 200, "123", ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    if case_name == "multi_param_route" {
        benchmark_dispatch(
            "router/multi_param_route", router, make_request(HttpMethod.Get, "/users/123/posts/456"),
            RouteOutcome.Handled, 200, "123:456", ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    if case_name == "query_parse" {
        benchmark_dispatch(
            "router/query_parse", plain_router,
            make_request(HttpMethod.Get, "/search?q=feather&limit=10&sort=name&page=2"),
            RouteOutcome.Handled, 200, "feather:10", ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    if case_name == "param_and_query" {
        benchmark_dispatch(
            "router/param_and_query", router,
            make_request(HttpMethod.Get, "/items/77?sort=price&page=3&limit=25"),
            RouteOutcome.Handled, 200, "77:price", ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    if case_name == "not_found" {
        benchmark_dispatch(
            "router/not_found", router, make_request(HttpMethod.Get, "/missing/path"),
            RouteOutcome.NotFound, 404, "Not Found", ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    if case_name == "method_not_allowed" {
        benchmark_dispatch(
            "router/method_not_allowed", router, make_request(HttpMethod.Get, "/only"),
            RouteOutcome.MethodNotAllowed, 405, "Method Not Allowed",
            ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    if case_name == "automatic_options" {
        benchmark_dispatch(
            "router/automatic_options", router, make_request(HttpMethod.Options, "/both"),
            RouteOutcome.Handled, 204, "", ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    if case_name == "middleware_one" {
        var middleware_router: Router<BenchHandler, BenchMiddleware> = new_router<BenchHandler, BenchMiddleware>();
        assert(middleware_router.get("/", BenchHandler.Home) == RouterError.Ok);
        assert(middleware_router.use(BenchMiddleware.Header) == RouterError.Ok);
        benchmark_dispatch(
            "router/middleware_one", middleware_router, make_request(HttpMethod.Get, "/"),
            RouteOutcome.Handled, 200, "ok", ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    if case_name == "middleware_three" {
        var middleware_router: Router<BenchHandler, BenchMiddleware> = new_router<BenchHandler, BenchMiddleware>();
        assert(middleware_router.get("/", BenchHandler.Home) == RouterError.Ok);
        assert(middleware_router.use(BenchMiddleware.Header) == RouterError.Ok);
        assert(middleware_router.use(BenchMiddleware.Noop) == RouterError.Ok);
        assert(middleware_router.use(BenchMiddleware.Header) == RouterError.Ok);
        benchmark_dispatch(
            "router/middleware_three", middleware_router, make_request(HttpMethod.Get, "/"),
            RouteOutcome.Handled, 200, "ok", ops, sample_count, bench_handler, bench_middleware
        );
        return;
    }
    print("unknown case: ", case_name, "\n");
}
