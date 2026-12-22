import feather from "../../src";
import common from "../common";
import std;
import os;

fn operation_response_get(resp: const HttpResponse&, out: u8[..MAX_HTTP_RESPONSE_LEN]&) -> SerializeError {
    return serialize_response_checked(resp, out);
}

fn operation_response_head(resp: const HttpResponse&, out: u8[..MAX_HTTP_RESPONSE_LEN]&) -> SerializeError {
    return serialize_response_checked(resp, HttpMethod.Head, out);
}

fn operation_request_get(req: const HttpRequest&, out: u8[..MAX_HTTP_RESPONSE_LEN]&) -> SerializeError {
    return serialize_request_checked(req, out);
}

fn operation_response_small(resp: const HttpResponse&, out: u8[..64]&) -> SerializeError {
    return serialize_response_checked(resp, out);
}

fn percentile_ns(latencies: const i64[2000]&, count: i64, percentile: i64) -> i64 {
    var index = ((count * percentile) + 99) / 100 - 1;
    if index < 0 { index = 0; }
    if index >= count { index = count - 1; }
    return latencies[index];
}

fn push_repeated<B>(out: B&, byte: u8, count: i64) {
    for i in count {
        out.push(byte);
    }
}

fn report(
    name: const u8[:],
    ops: i64,
    elapsed_ns: i64,
    wire_bytes: i64,
    successful: i64,
    rejected: i64,
    latencies: const i64[2000]&,
    sample_count: i64,
    latency_sum: i64,
    output_bytes: i64
) {
    let ops_f = ops as f64;
    let elapsed_f = elapsed_ns as f64;
    let ops_per_sec = ops_f * 1000000000.0 / elapsed_f;
    let bytes_per_sec = (wire_bytes * ops) * 1000000000.0 / elapsed_f;
    print(
        "BENCH name=", name,
        " ops=", ops,
        " output_bytes=", output_bytes,
        " elapsed_ns=", elapsed_ns,
        " ops_per_sec=", ops_per_sec,
        " bytes_per_sec=", bytes_per_sec,
        " successful=", successful,
        " rejected=", rejected,
        " latency_samples=", sample_count,
        " latency_avg_ns=", latency_sum / sample_count,
        " p50_ns=", percentile_ns(latencies, sample_count, 50),
        " p95_ns=", percentile_ns(latencies, sample_count, 95),
        " p99_ns=", percentile_ns(latencies, sample_count, 99),
        "\n"
    );
}

fn bench_response_case<F>(
    name: const u8[:],
    resp: const HttpResponse&,
    expected: const u8[:],
    expected_error: SerializeError,
    ops: i64,
    sample_count: i64
) {
    var out: u8[..MAX_HTTP_RESPONSE_LEN] = [];
    let check = F(resp, out);
    if check != expected_error {
        print("case validation error mismatch: ", name, " error=", check, "\n");
        return;
    }
    if expected_error == SerializeError.Ok {
        if expected.len > 0 && out != expected {
            print("case validation output mismatch: ", name, "\nwire=", out, "\n");
            return;
        }
        if out.len == 0 {
            print("case validation empty output: ", name, "\n");
            return;
        }
    } else if out.len != 0 {
        print("case validation partial output: ", name, "\n");
        return;
    }
    let output_bytes = out.len;

    var checksum: i64 = 0;
    for i in 10000 {
        out.clear();
        let result = F(resp, out);
        checksum += out.len;
        if result == SerializeError.InvalidHeader { checksum += 1; }
    }

    var latencies: i64[2000] = [0; 2000];
    for i in sample_count {
        out.clear();
        let started = bench_now_ns();
        let result = F(resp, out);
        let elapsed = bench_now_ns() - started;
        latencies[i] = elapsed;
        checksum += out.len;
        if result == SerializeError.InvalidHeader { checksum += 1; }
    }
    bench_sort_i64(latencies[0], sample_count);
    var latency_sum: i64 = 0;
    for i in sample_count {
        latency_sum += latencies[i];
    }

    var successful: i64 = 0;
    var rejected: i64 = 0;
    let started = bench_now_ns();
    for i in ops {
        out.clear();
        let result = F(resp, out);
        if result == SerializeError.Ok {
            successful += 1;
        } else {
            rejected += 1;
        }
        checksum += out.len;
    }
    let elapsed_ns = bench_now_ns() - started;
    if checksum == -1 {
        print("unreachable\n");
    }
    report(name, ops, elapsed_ns, output_bytes, successful, rejected, latencies, sample_count, latency_sum, output_bytes);
}

fn bench_small_capacity_case(
    name: const u8[:],
    resp: const HttpResponse&,
    ops: i64,
    sample_count: i64
) {
    var out: u8[..64] = [];
    let check = serialize_response_checked(resp, out);
    if check != SerializeError.BufferTooSmall || out.len != 0 {
        print("capacity case validation failed: ", name, "\n");
        return;
    }
    var checksum: i64 = 0;
    for i in 10000 {
        out.clear();
        let result = serialize_response_checked(resp, out);
        if result == SerializeError.BufferTooSmall { checksum += 1; }
    }
    var latencies: i64[2000] = [0; 2000];
    for i in sample_count {
        out.clear();
        let started = bench_now_ns();
        let result = serialize_response_checked(resp, out);
        let elapsed = bench_now_ns() - started;
        latencies[i] = elapsed;
        if result == SerializeError.BufferTooSmall { checksum += 1; }
    }
    bench_sort_i64(latencies[0], sample_count);
    var latency_sum: i64 = 0;
    for i in sample_count {
        latency_sum += latencies[i];
    }
    var successful: i64 = 0;
    var rejected: i64 = 0;
    let started = bench_now_ns();
    for i in ops {
        out.clear();
        let result = serialize_response_checked(resp, out);
        if result == SerializeError.Ok { successful += 1; } else { rejected += 1; }
        checksum += out.len;
    }
    let elapsed_ns = bench_now_ns() - started;
    if checksum == -1 {
        print("unreachable\n");
    }
    report(name, ops, elapsed_ns, 0, successful, rejected, latencies, sample_count, latency_sum, 0);
}

fn bench_request_case<F>(
    name: const u8[:],
    req: const HttpRequest&,
    expected: const u8[:],
    ops: i64,
    sample_count: i64
) {
    var out: u8[..MAX_HTTP_RESPONSE_LEN] = [];
    let check = F(req, out);
    if check != SerializeError.Ok || (expected.len > 0 && out != expected) || out.len == 0 {
        print("request case validation failed: ", name, "\nwire=", out, "\n");
        return;
    }
    let output_bytes = out.len;
    var checksum: i64 = 0;
    for i in 10000 {
        out.clear();
        let result = F(req, out);
        checksum += out.len;
    }
    var latencies: i64[2000] = [0; 2000];
    for i in sample_count {
        out.clear();
        let started = bench_now_ns();
        let result = F(req, out);
        let elapsed = bench_now_ns() - started;
        latencies[i] = elapsed;
        checksum += out.len;
    }
    bench_sort_i64(latencies[0], sample_count);
    var latency_sum: i64 = 0;
    for i in sample_count {
        latency_sum += latencies[i];
    }
    var successful: i64 = 0;
    var rejected: i64 = 0;
    let started = bench_now_ns();
    for i in ops {
        out.clear();
        let result = F(req, out);
        if result == SerializeError.Ok { successful += 1; } else { rejected += 1; }
        checksum += out.len;
    }
    let elapsed_ns = bench_now_ns() - started;
    if checksum == -1 {
        print("unreachable\n");
    }
    report(name, ops, elapsed_ns, output_bytes, successful, rejected, latencies, sample_count, latency_sum, output_bytes);
}

fn make_response(body: const u8[:], header_count: i64) -> HttpResponse {
    var response = new_response(200);
    for i in header_count {
        set_header(response, "X-Bench-Header", "benchmark-value");
    }
    if header_count >= 2 { set_header(response, "Content-Type", "text/plain"); }
    if header_count >= 3 { set_header(response, "Cache-Control", "no-store"); }
    if header_count >= 4 { set_header(response, "X-Frame-Options", "DENY"); }
    if header_count >= 5 { set_header(response, "X-Content-Type-Options", "nosniff"); }
    if header_count >= 6 { set_header(response, "Server", "feather-bench"); }
    set_body(response, body);
    return response;
}

fn make_request(body: const u8[:], header_count: i64) -> HttpRequest {
    var request = HttpRequest {
        method: HttpMethod.Post,
        target: "/submit?mode=bench",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };
    add_header(request.headers, "Host", "localhost");
    for i in header_count {
        add_header(request.headers, "X-Bench", "value");
    }
    if body.len > 0 {
        add_header(request.headers, "Content-Type", "application/octet-stream");
    }
    request.body.append(body);
    return request;
}

fn main() {
    if arg_count() < 2 {
        print("usage: serializer_bench <case> [ops] [samples]\n");
        return;
    }
    var case_name: u8[>..] = [];
    arg(1, case_name);
    var ops: i64 = 100000;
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

    var small: u8[..MAX_HTTP_BODY_LEN] = [];
    push_repeated(small, 97, 16);
    var medium: u8[..MAX_HTTP_BODY_LEN] = [];
    push_repeated(medium, 98, 1024);
    var large: u8[..MAX_HTTP_BODY_LEN] = [];
    push_repeated(large, 99, 4096);
    var max_body: u8[..MAX_HTTP_BODY_LEN] = [];
    push_repeated(max_body, 100, MAX_HTTP_BODY_LEN);
    var binary: u8[..MAX_HTTP_BODY_LEN] = [];
    for i in 1024 {
        binary.push((i % 256) as u8);
    }

    if case_name == "response_minimal" {
        var response = new_response(200);
        set_body(response, "ok");
        bench_response_case(
            "serializer/response_minimal",
            response,
            "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok",
            SerializeError.Ok,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "response_multiple_headers" {
        var response = make_response(small, 6);
        bench_response_case(
            "serializer/response_multiple_headers",
            response,
            "",
            SerializeError.Ok,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "response_small_text" {
        var response = new_response(200);
        set_header(response, "Content-Type", "text/plain");
        set_body(response, "Hello from Feather!");
        bench_response_case(
            "serializer/response_small_text",
            response,
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 19\r\n\r\nHello from Feather!",
            SerializeError.Ok,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "response_medium" {
        var response = new_response(200);
        set_header(response, "Content-Type", "application/octet-stream");
        set_body(response, medium);
        bench_response_case(
            "serializer/response_medium",
            response, "", SerializeError.Ok,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "response_large" {
        var response = new_response(200);
        set_header(response, "Content-Type", "application/octet-stream");
        set_body(response, large);
        bench_response_case(
            "serializer/response_large",
            response, "", SerializeError.Ok,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "response_near_max" {
        var response = new_response(200);
        set_header(response, "Content-Type", "application/octet-stream");
        set_body(response, max_body);
        bench_response_case(
            "serializer/response_near_max",
            response, "", SerializeError.Ok,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "response_binary" {
        var response = new_response(200);
        set_header(response, "Content-Type", "application/octet-stream");
        set_body(response, binary);
        bench_response_case(
            "serializer/response_binary",
            response, "", SerializeError.Ok,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "response_head" {
        var response = new_response(200);
        set_header(response, "Content-Type", "text/plain");
        set_body(response, medium);
        bench_response_case(
            "serializer/response_head",
            response,
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 1024\r\n\r\n",
            SerializeError.Ok,
            ops, sample_count, operation_response_head
        );
        return;
    }
    if case_name == "response_bodyless_204" {
        var response = new_response(204);
        set_body(response, "ignored");
        bench_response_case(
            "serializer/response_bodyless_204",
            response,
            "HTTP/1.1 204 No Content\r\n\r\n",
            SerializeError.Ok,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "response_capacity_failure" {
        var response = new_response(200);
        set_body(response, medium);
        bench_small_capacity_case("serializer/response_capacity_failure", response, ops, sample_count);
        return;
    }
    if case_name == "response_invalid_header" {
        var response = new_response(200);
        response.headers.push(HttpHeader { name: str("Bad Name"), value: str("value") });
        set_body(response, "bad");
        bench_response_case(
            "serializer/response_invalid_header",
            response, "", SerializeError.InvalidHeader,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "response_status_201" {
        var response = new_response(201);
        set_body(response, "created");
        bench_response_case(
            "serializer/response_status_201",
            response,
            "HTTP/1.1 201 Created\r\nContent-Length: 7\r\n\r\ncreated",
            SerializeError.Ok,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "response_status_404" {
        var response = new_response(404);
        set_body(response, "Not Found");
        bench_response_case(
            "serializer/response_status_404",
            response,
            "HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\n\r\nNot Found",
            SerializeError.Ok,
            ops, sample_count, operation_response_get
        );
        return;
    }
    if case_name == "request_minimal" {
        var request = HttpRequest {
            method: HttpMethod.Get,
            target: "/",
            version: HttpVersion.Http11,
            body: "",
            headers: []
        };
        add_header(request.headers, "Host", "localhost");
        bench_request_case(
            "serializer/request_minimal",
            request,
            "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n",
            ops, sample_count, operation_request_get
        );
        return;
    }
    if case_name == "request_multiple_headers" {
        var request = make_request("", 6);
        bench_request_case(
            "serializer/request_multiple_headers",
            request, "", ops, sample_count, operation_request_get
        );
        return;
    }
    if case_name == "request_post_medium" {
        var request = make_request(medium, 2);
        bench_request_case(
            "serializer/request_post_medium",
            request, "", ops, sample_count, operation_request_get
        );
        return;
    }
    print("unknown case: ", case_name, "\n");
}
