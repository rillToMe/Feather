import http;
import router;
import server;
import tcp;

fn build_internal_error_response() -> HttpResponse {
    var response = new_response(500);
    set_header(response, "Content-Type", "text/plain");
    set_header(response, "Connection", "close");
    set_body(response, http_reason_phrase(500));
    return response;
}

fn dispatch_request<H, M, HandlerF, MiddlewareF>(
    router:   const Router<H, M>&,
    request:  HttpRequest&,
    response: HttpResponse&
) -> RouteOutcome {
    response.status = 200;
    response.headers.clear();
    response.body.clear();
    set_header(response, "Connection", "close");

    var before_ran: i64 = 0;
    var stopped = false;
    var outcome = RouteOutcome.Handled;

    for middleware in router.middleware {
        if stopped {
            break;
        }
        before_ran += 1;
        let action = MiddlewareF(
            middleware,
            MiddlewarePhase.Before,
            request,
            response,
        );
        if action == MiddlewareAction.Stop {
            stopped = true;
            outcome = RouteOutcome.MiddlewareStopped;
        } else if action == MiddlewareAction.Error {
            stopped = true;
            outcome = RouteOutcome.Error;
            response = build_internal_error_response();
        }
    }

    if !stopped {
        let matched = match_route(router, request.method, request.target);
        if matched.status == RouteMatchStatus.Matched {
            let result = HandlerF(
                matched.handler,
                request,
                matched.params,
                response,
            );
            if result == HandlerResult.Error {
                outcome = RouteOutcome.Error;
                response = build_internal_error_response();
            }
        } else if matched.status == RouteMatchStatus.AutomaticOptions {
            response = build_options_response(matched.allow);
        } else if matched.status == RouteMatchStatus.MethodNotAllowed {
            outcome = RouteOutcome.MethodNotAllowed;
            response = build_method_not_allowed_response(matched.allow);
        } else {
            outcome = RouteOutcome.NotFound;
            response = build_not_found_response();
        }
    }

    var after_index = before_ran - 1;
    var after_stopped = false;
    while after_index >= 0 && !after_stopped {
        let action = MiddlewareF(
            router.middleware[after_index],
            MiddlewarePhase.After,
            request,
            response,
        );
        if action == MiddlewareAction.Stop {
            after_stopped = true;
        } else if action == MiddlewareAction.Error {
            outcome = RouteOutcome.Error;
            response = build_internal_error_response();
            after_stopped = true;
        }
        after_index -= 1;
    }

    return outcome;
}

fn handle_routed_connection_config<H, M, HandlerF, MiddlewareF>(
    connection: u64,
    router:     const Router<H, M>&,
    config:     const ServerConfig&,
    out_error:  i64&
) -> bool {
    fn respond(request: HttpRequest&, response: HttpResponse&) {
        dispatch_request(router, request, response, HandlerF, MiddlewareF);
    }
    return handle_http_connection_config_with(
        connection,
        config,
        out_error,
        respond,
    );
}

fn handle_routed_connection<H, M, HandlerF, MiddlewareF>(
    connection: u64,
    router:     const Router<H, M>&,
    out_error:  i64&
) -> bool {
    let config = default_server_config();
    return handle_routed_connection_config(
        connection,
        router,
        config,
        out_error,
        HandlerF,
        MiddlewareF,
    );
}

fn serve_routed_once_config<H, M, HandlerF, MiddlewareF>(
    listener:  u64,
    router:    const Router<H, M>&,
    config:    const ServerConfig&,
    out_error: i64&
) -> bool {
    out_error = 0;

    let config_error = validate_server_config(config);
    if config_error != ServerConfigError.Ok {
        out_error = server_config_error_code(config_error);
        return false;
    }

    var connection: u64 = 0;
    if !tcp_accept(listener, connection, out_error) {
        return false;
    }

    var timeout_error: i64 = 0;
    if !tcp_set_timeouts(
        connection,
        config.recv_timeout_ms,
        config.send_timeout_ms,
        timeout_error,
    ) {
        var close_error: i64 = 0;
        tcp_close(connection, close_error);
        out_error = timeout_error;
        return true;
    }

    var connection_error: i64 = 0;
    handle_routed_connection_config(
        connection,
        router,
        config,
        connection_error,
        HandlerF,
        MiddlewareF,
    );
    out_error = connection_error;
    return true;
}

fn serve_routed_once<H, M, HandlerF, MiddlewareF>(
    listener:  u64,
    router:    const Router<H, M>&,
    out_error: i64&
) -> bool {
    let config = default_server_config();
    return serve_routed_once_config(
        listener,
        router,
        config,
        out_error,
        HandlerF,
        MiddlewareF,
    );
}

fn listen_config<H, M, HandlerF, MiddlewareF>(
    app:       const Router<H, M>&,
    config:    const ServerConfig&,
    out_error: i64&
) -> bool {
    out_error = 0;

    let config_error = validate_server_config(config);
    if config_error != ServerConfigError.Ok {
        out_error = server_config_error_code(config_error);
        return false;
    }

    var address: u32 = 0;
    if !parse_ipv4_address(config.bind_address, address) {
        out_error = SERVER_ERROR_INVALID_BIND_ADDRESS;
        return false;
    }

    var error: i64 = 0;
    if !tcp_init(error) {
        out_error = error;
        return false;
    }

    var listener: u64 = 0;
    var bound_port: i32 = 0;
    if !tcp_listen_ipv4(
        address,
        config.port,
        listener,
        bound_port,
        error,
    ) {
        var listen_error = error;
        var cleanup_error: i64 = 0;
        tcp_cleanup(cleanup_error);
        out_error = listen_error;
        return false;
    }

    var ok = true;
    loop {
        var connection_error: i64 = 0;
        if !serve_routed_once_config(
            listener,
            app,
            config,
            connection_error,
            HandlerF,
            MiddlewareF,
        ) {
            ok = false;
            out_error = connection_error;
            break;
        }
    }

    var close_error: i64 = 0;
    if !tcp_close(listener, close_error) && out_error == 0 {
        out_error = close_error;
    }
    var cleanup_error: i64 = 0;
    if !tcp_cleanup(cleanup_error) && out_error == 0 {
        out_error = cleanup_error;
    }
    return ok;
}

fn listen<H, M, HandlerF, MiddlewareF>(
    app:  const Router<H, M>&,
    port: i32
) -> bool {
    var config = default_server_config();
    config.port = port;
    var error: i64 = 0;
    return listen_config(app, config, error, HandlerF, MiddlewareF);
}
