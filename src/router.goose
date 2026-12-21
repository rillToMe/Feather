import http;

let MAX_ROUTE_PARAMS = 8;
let MAX_ROUTE_PARAM_NAME_LEN = 32;
let MAX_ROUTE_PARAM_VALUE_LEN = MAX_HTTP_TARGET_LEN;
let MAX_MIDDLEWARE = 16;

let ROUTE_ALLOW_GET = 1;
let ROUTE_ALLOW_HEAD = 2;
let ROUTE_ALLOW_POST = 4;
let ROUTE_ALLOW_PUT = 8;
let ROUTE_ALLOW_PATCH = 16;
let ROUTE_ALLOW_DELETE = 32;
let ROUTE_ALLOW_OPTIONS = 64;

enum RouterError {
    Ok,
    InvalidPattern,
    DuplicateRoute,
    UnsupportedMethod,
    TooManyMiddleware
}

enum RouteMatchStatus {
    NotFound,
    MethodNotAllowed,
    Matched
}

enum MiddlewarePhase {
    Before,
    After
}

enum MiddlewareAction {
    Continue,
    Stop,
    Error
}

enum HandlerResult {
    Ok,
    Error
}

enum RouteOutcome {
    Handled,
    NotFound,
    MethodNotAllowed,
    MiddlewareStopped,
    Error
}

struct RouteParam {
    name: u8[..MAX_ROUTE_PARAM_NAME_LEN],
    value: u8[..MAX_ROUTE_PARAM_VALUE_LEN]
}

struct RouteParams {
    items: RouteParam[..MAX_ROUTE_PARAMS]
}

struct Route<H> {
    method: HttpMethod,
    pattern: u8[],
    handler: H
}

struct Router<H, M> {
    middleware: M[..MAX_MIDDLEWARE],
    routes: Route<H>[>..]
}

struct RouteMatch<H> {
    status: RouteMatchStatus,
    handler: H,
    params: RouteParams,
    allow: i64
}

struct RouteSegment {
    start: i64,
    end: i64,
    next: i64,
    done: bool
}

fn new_router<H, M>() -> Router<H, M> {
    return Router<H, M> {
        middleware: [],
        routes: []
    };
}

fn is_supported_route_method(method: HttpMethod) -> bool {
    if method == HttpMethod.Get { return true; }
    if method == HttpMethod.Post { return true; }
    if method == HttpMethod.Put { return true; }
    if method == HttpMethod.Patch { return true; }
    if method == HttpMethod.Delete { return true; }
    if method == HttpMethod.Head { return true; }
    if method == HttpMethod.Options { return true; }
    return false;
}

fn http_method_bit(method: HttpMethod) -> i64 {
    if method == HttpMethod.Get { return ROUTE_ALLOW_GET; }
    if method == HttpMethod.Head { return ROUTE_ALLOW_HEAD; }
    if method == HttpMethod.Post { return ROUTE_ALLOW_POST; }
    if method == HttpMethod.Put { return ROUTE_ALLOW_PUT; }
    if method == HttpMethod.Patch { return ROUTE_ALLOW_PATCH; }
    if method == HttpMethod.Delete { return ROUTE_ALLOW_DELETE; }
    if method == HttpMethod.Options { return ROUTE_ALLOW_OPTIONS; }
    return 0;
}

fn is_route_param_name_char(c: u8) -> bool {
    if c >= 48 && c <= 57 { return true; }
    if c >= 65 && c <= 90 { return true; }
    if c >= 97 && c <= 122 { return true; }
    return c == 95;
}

fn validate_route_pattern(pattern: const u8[:]) -> bool {
    if pattern.len == 0 || pattern[0] != 47 {
        return false;
    }
    if pattern.len > MAX_HTTP_TARGET_LEN {
        return false;
    }

    var i = 0;
    while i < pattern.len {
        let c = pattern[i];
        if c < 33 || c > 126 || c == 63 {
            return false;
        }
        i += 1;
    }

    if pattern == "/" {
        return true;
    }

    var seen = RouteParams { items: [] };
    var pos = 1;
    loop {
        var end = pos;
        while end < pattern.len && pattern[end] != 47 {
            end += 1;
        }

        let segment_len = end - pos;
        if segment_len == 0 {
            if pos != pattern.len {
                return false;
            }
        } else if pattern[pos] == 58 {
            let name_len = segment_len - 1;
            if name_len <= 0 || name_len > MAX_ROUTE_PARAM_NAME_LEN {
                return false;
            }

            var ni = pos + 1;
            while ni < end {
                if !is_route_param_name_char(pattern[ni]) {
                    return false;
                }
                ni += 1;
            }

            let name = pattern[pos + 1..end];
            for j in seen.items.len {
                if seen.items[j].name == name {
                    return false;
                }
            }
            if seen.items.len >= MAX_ROUTE_PARAMS {
                return false;
            }

            var param = RouteParam { name: "", value: "" };
            param.name.append(name);
            seen.items.push(param);
        }

        if end == pattern.len {
            break;
        }
        pos = end + 1;
    }

    return true;
}

fn route_next_segment(s: const u8[:], pos: i64) -> RouteSegment {
    var end = pos;
    while end < s.len && s[end] != 47 {
        end += 1;
    }

    return RouteSegment {
        start: pos,
        end: end,
        next: end + 1,
        done: end == s.len
    };
}

fn route_patterns_equivalent(a: const u8[:], b: const u8[:]) -> bool {
    if a == "/" || b == "/" {
        return a == b;
    }

    var ap = 1;
    var bp = 1;
    loop {
        let aseg = route_next_segment(a, ap);
        let bseg = route_next_segment(b, bp);
        let a_param = aseg.end > aseg.start && a[aseg.start] == 58;
        let b_param = bseg.end > bseg.start && b[bseg.start] == 58;

        if a_param && b_param {
        } else if !a_param && !b_param {
            if a[aseg.start..aseg.end] != b[bseg.start..bseg.end] {
                return false;
            }
        } else {
            return false;
        }

        if aseg.done || bseg.done {
            return aseg.done && bseg.done;
        }
        ap = aseg.next;
        bp = bseg.next;
    }
}

fn route_match_pattern(
    pattern: const u8[:],
    path:    const u8[:],
    params:  RouteParams&
) -> bool {
    if path.len == 0 || path[0] != 47 {
        return false;
    }

    if pattern == "/" {
        return path == "/";
    }

    var candidate = RouteParams { items: [] };
    var pp = 1;
    var tp = 1;

    loop {
        let ps = route_next_segment(pattern, pp);
        let ts = route_next_segment(path, tp);
        let pseg = pattern[ps.start..ps.end];
        let tseg = path[ts.start..ts.end];

        if pseg.len > 0 && pseg[0] == 58 {
            if tseg.len == 0 {
                return false;
            }
            if candidate.items.len >= MAX_ROUTE_PARAMS {
                return false;
            }
            if tseg.len > MAX_ROUTE_PARAM_VALUE_LEN {
                return false;
            }

            var param = RouteParam { name: "", value: "" };
            param.name.append(pattern[ps.start + 1..ps.end]);
            param.value.append(tseg);
            candidate.items.push(param);
        } else if pseg != tseg {
            return false;
        }

        if ps.done || ts.done {
            if ps.done && ts.done {
                params = candidate;
                return true;
            }
            return false;
        }

        pp = ps.next;
        tp = ts.next;
    }
}

fn route<H, M>(
    router:  Router<H, M>&,
    method:  HttpMethod,
    pattern: const u8[:],
    handler: H
) -> RouterError {
    if !is_supported_route_method(method) {
        return RouterError.UnsupportedMethod;
    }
    if !validate_route_pattern(pattern) {
        return RouterError.InvalidPattern;
    }

    for existing in router.routes {
        if existing.method == method && route_patterns_equivalent(existing.pattern, pattern) {
            return RouterError.DuplicateRoute;
        }
    }

    router.routes.push(Route<H> {
        method: method,
        pattern: str(pattern),
        handler: handler
    });
    return RouterError.Ok;
}

fn get<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError {
    return route(router, HttpMethod.Get, pattern, handler);
}

fn post<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError {
    return route(router, HttpMethod.Post, pattern, handler);
}

fn put<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError {
    return route(router, HttpMethod.Put, pattern, handler);
}

fn patch<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError {
    return route(router, HttpMethod.Patch, pattern, handler);
}

fn delete<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError {
    return route(router, HttpMethod.Delete, pattern, handler);
}

fn head<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError {
    return route(router, HttpMethod.Head, pattern, handler);
}

fn options<H, M>(router: Router<H, M>&, pattern: const u8[:], handler: H) -> RouterError {
    return route(router, HttpMethod.Options, pattern, handler);
}

fn use<H, M>(router: Router<H, M>&, middleware: M) -> RouterError {
    if router.middleware.len >= router.middleware.cap {
        return RouterError.TooManyMiddleware;
    }
    router.middleware.push(middleware);
    return RouterError.Ok;
}

fn match_route<H, M>(
    router: const Router<H, M>&,
    method: HttpMethod,
    target: const u8[:]
) -> RouteMatch<H> {
    var path_end = target.len;
    for i in target.len {
        if target[i] == 63 {
            path_end = i;
            break;
        }
    }
    let path = target[0..path_end];

    var params = RouteParams { items: [] };
    var allow: i64 = 0;
    var matched = false;
    var handler: H = default<H>();

    for existing in router.routes {
        var candidate = RouteParams { items: [] };
        if route_match_pattern(existing.pattern, path, candidate) {
            allow |= http_method_bit(existing.method);
            if existing.method == HttpMethod.Get {
                allow |= ROUTE_ALLOW_HEAD;
            }
            if existing.method == method && !matched {
                matched = true;
                handler = existing.handler;
                params = candidate;
            }
        }
    }

    if matched {
        return RouteMatch<H> {
            status: RouteMatchStatus.Matched,
            handler: handler,
            params: params,
            allow: allow
        };
    }

    if method == HttpMethod.Head {
        for existing in router.routes {
            if existing.method == HttpMethod.Get {
                var candidate = RouteParams { items: [] };
                if route_match_pattern(existing.pattern, path, candidate) {
                    return RouteMatch<H> {
                        status: RouteMatchStatus.Matched,
                        handler: existing.handler,
                        params: candidate,
                        allow: allow
                    };
                }
            }
        }
    }

    if allow != 0 {
        return RouteMatch<H> {
            status: RouteMatchStatus.MethodNotAllowed,
            handler: default<H>(),
            params: params,
            allow: allow
        };
    }

    return RouteMatch<H> {
        status: RouteMatchStatus.NotFound,
        handler: default<H>(),
        params: params,
        allow: 0
    };
}

fn get_route_param(params: const RouteParams&, name: const u8[:]) -> const u8[:] {
    for i in params.items.len {
        if params.items[i].name == name {
            return params.items[i].value;
        }
    }
    return "";
}

fn append_allow_method<B>(
    out:   B&,
    allow: i64,
    bit:   i64,
    name:  const u8[:]
) {
    if (allow & bit) == 0 {
        return;
    }
    if out.len > 0 {
        out.append(", ");
    }
    out.append(name);
}

fn build_not_found_response() -> HttpResponse {
    var response = new_response(404);
    set_header(response, "Content-Type", "text/plain");
    set_header(response, "Connection", "close");
    set_body(response, http_reason_phrase(404));
    return response;
}

fn build_method_not_allowed_response(allow: i64) -> HttpResponse {
    var allow_text: u8[..128] = [];
    append_allow_method(allow_text, allow, ROUTE_ALLOW_GET, "GET");
    append_allow_method(allow_text, allow, ROUTE_ALLOW_HEAD, "HEAD");
    append_allow_method(allow_text, allow, ROUTE_ALLOW_POST, "POST");
    append_allow_method(allow_text, allow, ROUTE_ALLOW_PUT, "PUT");
    append_allow_method(allow_text, allow, ROUTE_ALLOW_PATCH, "PATCH");
    append_allow_method(allow_text, allow, ROUTE_ALLOW_DELETE, "DELETE");
    append_allow_method(allow_text, allow, ROUTE_ALLOW_OPTIONS, "OPTIONS");

    var response = new_response(405);
    set_header(response, "Content-Type", "text/plain");
    set_header(response, "Connection", "close");
    if allow_text.len > 0 {
        set_header(response, "Allow", allow_text);
    }
    set_body(response, http_reason_phrase(405));
    return response;
}
