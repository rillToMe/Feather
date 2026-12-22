import feather from "../../src";
import common from "../common";
import std;
import os;

fn percentile_ns(latencies: const i64[2000]&, count: i64, percentile: i64) -> i64 {
    var index = ((count * percentile) + 99) / 100 - 1;
    if index < 0 { index = 0; }
    if index >= count { index = count - 1; }
    return latencies[index];
}

fn bench_facade_case<Action>(
    name: const u8[:],
    ops: i64,
    sample_count: i64
) {
    var checksum: i64 = 0;
    for i in 10000 {
        checksum += Action();
    }

    var latencies: i64[2000] = [0; 2000];
    for i in sample_count {
        let started = bench_now_ns();
        let value = Action();
        let elapsed = bench_now_ns() - started;
        latencies[i] = elapsed;
        checksum += value;
    }
    bench_sort_i64(latencies[0], sample_count);
    var latency_sum: i64 = 0;
    for i in sample_count {
        latency_sum += latencies[i];
    }

    var successful: i64 = 0;
    let started = bench_now_ns();
    for i in ops {
        let value = Action();
        checksum += value;
        if value >= 0 { successful += 1; }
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
        " successful=", successful,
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
        print("usage: facade_bench <case> [ops] [samples]\n");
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

    var raw = HttpRequest {
        method: HttpMethod.Get,
        target: "/users/42?q=feather&limit=10&offset=20&sort=name&filter=active&page=2&lang=en",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };
    raw.body.append("payload");
    add_header(raw.headers, "Host", "localhost");
    add_header(raw.headers, "Accept", "application/json");
    add_header(raw.headers, "X-Request-Id", "benchmark-request");
    var params = RouteParams { items: [] };
    params.items.push(RouteParam { name: "id", value: "42" });
    var req = feather::new_request(raw, params);

    if case_name == "request_accessors" {
        var checksum = req.method() == HttpMethod.Get;
        checksum = checksum && req.path() == "/users/42";
        checksum = checksum && req.param("id") == "42";
        checksum = checksum && req.header("x-request-id") == "benchmark-request";
        checksum = checksum && req.has_header("Host");
        checksum = checksum && req.body() == "payload";
        if !checksum {
            print("case validation failed: facade/request_accessors\n");
            return;
        }
        fn action() -> i64 {
            var total: i64 = 0;
            if req.method() == HttpMethod.Get { total += 1; }
            total += req.path().len;
            total += req.param("id").len;
            total += req.header("x-request-id").len;
            if req.has_header("accept") { total += 1; }
            total += req.body().len;
            return total;
        }
        bench_facade_case("facade/request_accessors", ops, sample_count, action);
        return;
    }
    if case_name == "request_query" {
        var scratch = QueryParams { items: [] };
        let first = req.query("q", scratch);
        let second = req.query("page", scratch);
        let missing = req.query("missing", scratch);
        if first.status != QueryParseStatus.Ok || first.value != "feather" ||
           second.value != "2" || missing.found {
            print("case validation failed: facade/request_query\n");
            return;
        }
        fn action() -> i64 {
            var total: i64 = 0;
            let q = req.query("q", scratch);
            total += q.value.len;
            let page = req.query("page", scratch);
            total += page.value.len;
            let missing = req.query("missing", scratch);
            if missing.found { total += 1; }
            return total;
        }
        bench_facade_case("facade/request_query", ops, sample_count, action);
        return;
    }
    if case_name == "response_text" {
        var check = feather::new_response(200);
        let s = check.status(200);
        let h = check.content_type("text/plain");
        let x = check.header("X-Bench", "value");
        let b = check.send("Hello from Feather!");
        if s != feather::ResponseStatusError.Ok ||
           h != HttpHeaderError.Ok || x != HttpHeaderError.Ok ||
           b != feather::ResponseBodyError.Ok {
            print("case validation failed: facade/response_text\n");
            return;
        }
        fn action() -> i64 {
            var res = feather::new_response(200);
            res.content_type("text/plain");
            res.header("X-Bench", "value");
            res.send("Hello from Feather!");
            return res.raw.status + res.raw.headers.len + res.raw.body.len;
        }
        bench_facade_case("facade/response_text", ops, sample_count, action);
        return;
    }
    if case_name == "response_json_small" {
        let value = "{\"ok\":true,\"service\":\"feather\",\"count\":42}";
        var check = feather::new_response(200);
        let result = check.json(value);
        if result != feather::ResponseJsonError.Ok ||
           get_header(check.raw.headers, "Content-Type") != "application/json" ||
           check.raw.body != value {
            print("case validation failed: facade/response_json_small\n");
            return;
        }
        fn action() -> i64 {
            var res = feather::new_response(200);
            let r = res.json("{\"ok\":true,\"service\":\"feather\",\"count\":42}");
            if r != feather::ResponseJsonError.Ok {
                return -1;
            }
            return res.raw.headers.len + res.raw.body.len;
        }
        bench_facade_case("facade/response_json_small", ops, sample_count, action);
        return;
    }
    if case_name == "response_json_invalid" {
        fn action() -> i64 {
            var res = feather::new_response(200);
            let r = res.json("{\"broken\":");
            if r != feather::ResponseJsonError.InvalidJson {
                return -1;
            }
            return res.raw.headers.len + res.raw.body.len + 1;
        }
        bench_facade_case("facade/response_json_invalid", ops, sample_count, action);
        return;
    }
    if case_name == "response_build_commit" {
        fn action() -> i64 {
            var res = feather::new_response(201);
            res.status(201);
            res.content_type("application/json");
            res.header("X-Bench", "value");
            res.send("{\"id\":42}");
            var committed = new_response(500);
            feather::commit_response(res, committed);
            return committed.status + committed.headers.len + committed.body.len;
        }
        bench_facade_case("facade/response_build_commit", ops, sample_count, action);
        return;
    }
    print("unknown case: ", case_name, "\n");
}
