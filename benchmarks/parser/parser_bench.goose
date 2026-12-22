import feather from "../../src";
import common from "../common";
import std;
import os;

fn empty_request() -> HttpRequest {
    return HttpRequest {
        method: HttpMethod.Get,
        target: "",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };
}

fn push_repeated<B>(out: B&, byte: u8, count: i64) {
    for i in count {
        out.push(byte);
    }
}

fn build_case<B>(name: const u8[:], out: B&) -> ParseStatus {
    out.clear();
    if name == "minimal_get" {
        out.append("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n");
        return ParseStatus.Ok;
    }
    if name == "multiple_headers" {
        out.append("GET /multi HTTP/1.1\r\nHost: localhost\r\nAccept: application/json\r\nUser-Agent: feather-bench/1.0\r\nX-One: 1\r\nX-Two: 2\r\nX-Three: 3\r\nX-Four: 4\r\nX-Five: 5\r\nX-Six: 6\r\nX-Seven: 7\r\n\r\n");
        return ParseStatus.Ok;
    }
    if name == "query_params" {
        out.append("GET /search?q=feather&limit=10&offset=20&sort=name&filter=active&page=2&lang=en&debug=0 HTTP/1.1\r\nHost: localhost\r\n\r\n");
        return ParseStatus.Ok;
    }
    if name == "path_params" {
        out.append("GET /users/123/posts/456/comments/789 HTTP/1.1\r\nHost: localhost\r\n\r\n");
        return ParseStatus.Ok;
    }
    if name == "post_small_body" {
        out.append("POST /submit HTTP/1.1\r\nHost: localhost\r\nContent-Type: text/plain\r\nContent-Length: 64\r\n\r\n");
        push_repeated(out, 97, 64);
        return ParseStatus.Ok;
    }
    if name == "post_medium_body" {
        out.append("POST /submit HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/octet-stream\r\nContent-Length: 1024\r\n\r\n");
        push_repeated(out, 98, 1024);
        return ParseStatus.Ok;
    }
    if name == "post_near_max_body" {
        out.append("POST /submit HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/octet-stream\r\nContent-Length: 8192\r\n\r\n");
        push_repeated(out, 99, 8192);
        return ParseStatus.Ok;
    }
    if name == "binary_body" {
        out.append("POST /bin HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/octet-stream\r\nContent-Length: 1024\r\n\r\n");
        for i in 1024 {
            out.push((i % 256) as u8);
        }
        return ParseStatus.Ok;
    }
    if name == "headers_and_query" {
        out.append("GET /items?category=books&page=3&limit=25&sort=price HTTP/1.1\r\nHost: localhost\r\nAccept: application/json\r\nAccept-Language: en-US\r\nX-Request-Id: abcdef123456\r\nCache-Control: no-cache\r\n\r\n");
        return ParseStatus.Ok;
    }
    if name == "invalid_request" {
        out.append("GET / HTTP/1.1\r\nBad Header: value\r\n\r\n");
        return ParseStatus.Error;
    }
    if name == "incomplete_request" {
        out.append("GET / HTTP/1.1\r\nHost: local");
        return ParseStatus.Incomplete;
    }
    if name == "conflicting_content_length" {
        out.append("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 3\r\nContent-Length: 4\r\n\r\nabc");
        return ParseStatus.Error;
    }
    if name == "unsupported_transfer_encoding" {
        out.append("POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n");
        return ParseStatus.Error;
    }
    if name == "max_target_body" {
        out.append("GET /");
        push_repeated(out, 97, MAX_HTTP_TARGET_LEN - 1);
        out.append(" HTTP/1.1\r\nHost: localhost\r\nContent-Length: 8192\r\n\r\n");
        push_repeated(out, 100, 8192);
        return ParseStatus.Ok;
    }
    if name == "max_headers" {
        out.append("GET /max_headers HTTP/1.1\r\nHost: localhost\r\nX-Big: ");
        push_repeated(out, 120, 16000);
        out.append("\r\n\r\n");
        return ParseStatus.Ok;
    }
    if name == "oversized_target" {
        out.append("GET /");
        push_repeated(out, 97, MAX_HTTP_TARGET_LEN);
        out.append(" HTTP/1.1\r\nHost: localhost\r\n\r\n");
        return ParseStatus.Error;
    }
    return ParseStatus.Error;
}

fn percentile_ns(latencies: const i64[2000]&, count: i64, percentile: i64) -> i64 {
    var index = ((count * percentile) + 99) / 100 - 1;
    if index < 0 { index = 0; }
    if index >= count { index = count - 1; }
    return latencies[index];
}

fn main() {
    if arg_count() < 2 {
        print("usage: parser_bench <case> [ops] [samples]\n");
        return;
    }
    var case_name: u8[>..] = [];
    arg(1, case_name);
    var operations: i64 = 100000;
    var sample_count: i64 = 2000;
    if arg_count() > 2 {
        var text: u8[>..] = [];
        arg(2, text);
        let parsed, ok = parse_int(text);
        if !ok || parsed <= 0 {
            print("invalid ops\n");
            return;
        }
        operations = parsed;
    }
    if arg_count() > 3 {
        var text: u8[>..] = [];
        arg(3, text);
        let parsed, ok = parse_int(text);
        if !ok || parsed <= 0 || parsed > 2000 {
            print("invalid samples\n");
            return;
        }
        sample_count = parsed;
    }

    var input: u8[>..] = [];
    let expected = build_case(case_name, input);
    var request = empty_request();
    let validation = parse_request(input, request);
    if validation.status != expected {
        print("case validation failed for ", case_name, "\n");
        return;
    }

    var checksum: i64 = 0;
    for i in 10000 {
        let result = parse_request(input, request);
        checksum += result.consumed;
    }

    var latencies: i64[2000] = [0; 2000];
    for i in sample_count {
        let started = bench_now_ns();
        let result = parse_request(input, request);
        let elapsed = bench_now_ns() - started;
        latencies[i] = elapsed;
        checksum += result.consumed;
    }
    bench_sort_i64(latencies[0], sample_count);
    var latency_sum: i64 = 0;
    for i in sample_count {
        latency_sum += latencies[i];
    }

    var successful: i64 = 0;
    var rejected: i64 = 0;
    let started = bench_now_ns();
    for i in operations {
        let result = parse_request(input, request);
        if result.status == ParseStatus.Ok {
            successful += 1;
        } else {
            rejected += 1;
        }
        checksum += result.consumed;
    }
    let elapsed_ns = bench_now_ns() - started;
    if checksum == -1 {
        print("unreachable\n");
    }

    let ops_f = operations as f64;
    let elapsed_f = elapsed_ns as f64;
    let ops_per_sec = ops_f * 1000000000.0 / elapsed_f;
    let bytes_per_sec = (input.len * operations) * 1000000000.0 / elapsed_f;
    print(
        "BENCH name=parser/", case_name,
        " ops=", operations,
        " input_bytes=", input.len,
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
