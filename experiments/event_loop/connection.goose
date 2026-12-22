import feather from "../../src";

let EVENT_MAX_CONNECTIONS = 64;
let EVENT_MAX_POLL_HANDLES = EVENT_MAX_CONNECTIONS + 1;
let EVENT_ACCEPT_BATCH = 16;
let EVENT_SEND_CHUNK_BYTES = 1024;
let EVENT_MAX_SEND_BUFFER_BYTES = 1048576;

let EVENT_FLAG_READABLE = 1;
let EVENT_FLAG_WRITABLE = 2;
let EVENT_FLAG_EXCEPTION = 4;

let EVENT_ERROR_NONE = 0;
let EVENT_ERROR_INVALID_PORT = -1;
let EVENT_ERROR_INVALID_HANDLE = -2;
let EVENT_ERROR_INVALID_ARGUMENT = -3;
let EVENT_ERROR_INVALID_TIMEOUT = -4;
let EVENT_ERROR_TOO_MANY_HANDLES = -5;
let EVENT_ERROR_WOULD_BLOCK = 10035;
let EVENT_ERROR_INTERRUPTED = 10004;

let EVENT_CONFIG_ERROR_INVALID_CAPACITY = -101;
let EVENT_CONFIG_ERROR_INVALID_REQUEST_LIMIT = -102;
let EVENT_CONFIG_ERROR_INVALID_RESPONSE_LIMIT = -103;
let EVENT_CONFIG_ERROR_INVALID_REQUEST_TIMEOUT = -104;
let EVENT_CONFIG_ERROR_INVALID_RESPONSE_TIMEOUT = -105;
let EVENT_CONFIG_ERROR_INVALID_POLL_INTERVAL = -106;
let EVENT_CONFIG_ERROR_INVALID_SEND_BUFFER = -107;

extern fn event_init(out_error: i64&) -> bool = "feather_event_init";
extern fn event_cleanup(out_error: i64&) -> bool = "feather_event_cleanup";
extern fn event_now_ms() -> i64 = "feather_event_now_ms";
extern fn event_listen(
    port:       i32,
    out_handle: u64&,
    out_port:   i32&,
    out_error:  i64&,
) -> bool = "feather_event_listen";
extern fn event_listen_ipv4(
    address_host_order: u32,
    port:               i32,
    out_handle:         u64&,
    out_port:           i32&,
    out_error:          i64&,
) -> bool = "feather_event_listen_ipv4";
extern fn event_accept(
    listener:   u64,
    out_handle: u64&,
    out_error:  i64&,
) -> i64 = "feather_event_accept";
extern fn event_poll(
    handles:        const u64[:],
    interest:       const u8[:],
    readiness:      u8[:],
    timeout_ms:     i64,
    out_ready_count: i64&,
    out_error:      i64&,
) -> bool = "feather_event_poll";
extern fn event_recv(
    connection: u64,
    buffer:     u8[:],
    out_error:  i64&,
) -> i64 = "feather_event_recv";
extern fn event_send(
    connection: u64,
    data:       const u8[:],
    out_error:  i64&,
) -> i64 = "feather_event_send";
extern fn event_close(handle: u64, out_error: i64&) -> bool = "feather_event_close";
extern fn event_set_send_buffer(
    handle:    u64,
    bytes:     i32,
    out_error: i64&,
) -> bool = "feather_event_set_send_buffer";

struct EventLoopConfig {
    capacity:                i64,
    max_request_len:         i64,
    max_response_len:        i64,
    request_timeout_ms:      i64,
    response_timeout_ms:     i64,
    poll_interval_ms:        i64 = 25,
    test_send_buffer_bytes:  i64 = 0
}

struct EventLoopSummary {
    accepted_connections:    i64,
    rejected_connections:    i64,
    closed_connections:      i64,
    completed_requests:      i64,
    parse_error_responses:   i64,
    handler_failures:        i64,
    serialization_failures:  i64,
    request_deadline_closes: i64,
    response_deadline_closes: i64,
    receive_errors:          i64,
    send_errors:             i64,
    partial_response_sends:  i64,
    send_blocked_events:     i64,
    peer_disconnects:        i64,
    accept_errors:           i64,
    poll_errors:             i64,
    close_errors:            i64,
    ticks:                   i64
}

enum ConnectionState {
    Free,
    ReadingRequest,
    RequestReady,
    Processing,
    WritingResponse,
    Closing
}

struct ConnectionSlot {
    state:                ConnectionState,
    handle:               u64,
    request_len:          i64,
    response_len:         i64,
    response_sent:        i64,
    request_deadline_ms:  i64,
    response_deadline_ms: i64,
    request_buffer:       u8[..MAX_HTTP_REQUEST_LEN],
    response_buffer:      u8[..MAX_HTTP_RESPONSE_LEN]
}

fn default_event_loop_config(capacity: i64) -> EventLoopConfig {
    return EventLoopConfig {
        capacity: capacity,
        max_request_len: MAX_HTTP_REQUEST_LEN,
        max_response_len: MAX_HTTP_RESPONSE_LEN,
        request_timeout_ms: SERVER_REQUEST_TIMEOUT_MS,
        response_timeout_ms: SERVER_REQUEST_TIMEOUT_MS,
        poll_interval_ms: 25,
        test_send_buffer_bytes: 0
    };
}

fn validate_event_loop_config(config: const EventLoopConfig&) -> i64 {
    if config.capacity < 1 || config.capacity > EVENT_MAX_CONNECTIONS {
        return EVENT_CONFIG_ERROR_INVALID_CAPACITY;
    }
    if config.max_request_len < 1 || config.max_request_len > MAX_HTTP_REQUEST_LEN {
        return EVENT_CONFIG_ERROR_INVALID_REQUEST_LIMIT;
    }
    if config.max_response_len < 1 || config.max_response_len > MAX_HTTP_RESPONSE_LEN {
        return EVENT_CONFIG_ERROR_INVALID_RESPONSE_LIMIT;
    }
    if config.request_timeout_ms < 0 {
        return EVENT_CONFIG_ERROR_INVALID_REQUEST_TIMEOUT;
    }
    if config.response_timeout_ms < 0 {
        return EVENT_CONFIG_ERROR_INVALID_RESPONSE_TIMEOUT;
    }
    if config.poll_interval_ms < 1 || config.poll_interval_ms > 1000 {
        return EVENT_CONFIG_ERROR_INVALID_POLL_INTERVAL;
    }
    if config.test_send_buffer_bytes < 0 || config.test_send_buffer_bytes > EVENT_MAX_SEND_BUFFER_BYTES {
        return EVENT_CONFIG_ERROR_INVALID_SEND_BUFFER;
    }
    return 0;
}

fn reset_event_loop_summary(summary: EventLoopSummary&) {
    summary.accepted_connections = 0;
    summary.rejected_connections = 0;
    summary.closed_connections = 0;
    summary.completed_requests = 0;
    summary.parse_error_responses = 0;
    summary.handler_failures = 0;
    summary.serialization_failures = 0;
    summary.request_deadline_closes = 0;
    summary.response_deadline_closes = 0;
    summary.receive_errors = 0;
    summary.send_errors = 0;
    summary.partial_response_sends = 0;
    summary.send_blocked_events = 0;
    summary.peer_disconnects = 0;
    summary.accept_errors = 0;
    summary.poll_errors = 0;
    summary.close_errors = 0;
    summary.ticks = 0;
}

fn new_connection_slot() -> ConnectionSlot {
    return ConnectionSlot {
        state: ConnectionState.Free,
        handle: 0,
        request_len: 0,
        response_len: 0,
        response_sent: 0,
        request_deadline_ms: 0,
        response_deadline_ms: 0,
        request_buffer: [],
        response_buffer: []
    };
}

fn reset_connection_slot(slot: ConnectionSlot&) {
    slot.state = ConnectionState.Free;
    slot.handle = 0;
    slot.request_len = 0;
    slot.response_len = 0;
    slot.response_sent = 0;
    slot.request_deadline_ms = 0;
    slot.response_deadline_ms = 0;
    slot.request_buffer.clear();
    slot.response_buffer.clear();
}

fn start_connection_slot(
    slot:          ConnectionSlot&,
    handle:        u64,
    request_limit: i64,
    deadline_ms:   i64
) {
    slot.state = ConnectionState.ReadingRequest;
    slot.handle = handle;
    slot.request_len = 0;
    slot.response_len = 0;
    slot.response_sent = 0;
    slot.request_deadline_ms = deadline_ms;
    slot.response_deadline_ms = 0;
    slot.request_buffer.clear();
    slot.request_buffer.resize(request_limit, 0);
    slot.response_buffer.clear();
}

fn close_connection_slot(slot: ConnectionSlot&, summary: EventLoopSummary&) {
    if slot.state == ConnectionState.Free {
        return;
    }
    slot.state = ConnectionState.Closing;
    if slot.handle != 0 {
        var close_error: i64 = 0;
        if !event_close(slot.handle, close_error) {
            summary.close_errors += 1;
        }
    }
    summary.closed_connections += 1;
    reset_connection_slot(slot);
}

fn write_connection_response(
    slot:    ConnectionSlot&,
    config:  const EventLoopConfig&,
    summary: EventLoopSummary&
) {
    while slot.state == ConnectionState.WritingResponse && slot.response_sent < slot.response_len {
        let remaining_before = slot.response_len - slot.response_sent;
        var chunk: i64 = remaining_before;
        if chunk > EVENT_SEND_CHUNK_BYTES {
            chunk = EVENT_SEND_CHUNK_BYTES;
        }
        let chunk_end = slot.response_sent + chunk;
        var send_error: i64 = 0;
        let sent = event_send(
            slot.handle,
            slot.response_buffer[slot.response_sent..chunk_end],
            send_error,
        );
        if sent < 0 {
            if send_error == EVENT_ERROR_WOULD_BLOCK {
                summary.send_blocked_events += 1;
                return;
            }
            if send_error == EVENT_ERROR_INTERRUPTED {
                continue;
            }
            summary.send_errors += 1;
            close_connection_slot(slot, summary);
            return;
        }
        if sent == 0 {
            summary.send_errors += 1;
            close_connection_slot(slot, summary);
            return;
        }
        if sent < remaining_before {
            summary.partial_response_sends += 1;
        }
        slot.response_sent += sent;
    }
    if slot.state == ConnectionState.WritingResponse {
        summary.completed_requests += 1;
        close_connection_slot(slot, summary);
    }
}

fn begin_writing_response(
    slot:     ConnectionSlot&,
    response: HttpResponse&,
    method:   HttpMethod,
    config:   const EventLoopConfig&,
    summary:  EventLoopSummary&
) -> bool {
    var output: u8[..] = [..config.max_response_len];
    slot.response_buffer.clear();
    let serialized = serialize_response_checked(response, method, output);
    if serialized != SerializeError.Ok {
        summary.serialization_failures += 1;
        close_connection_slot(slot, summary);
        return false;
    }
    slot.response_buffer.append(output);
    slot.response_len = slot.response_buffer.len;
    slot.response_sent = 0;
    if config.response_timeout_ms > 0 {
        slot.response_deadline_ms = event_now_ms() + config.response_timeout_ms;
    } else {
        slot.response_deadline_ms = 0;
    }
    slot.request_len = 0;
    slot.request_buffer.clear();
    slot.state = ConnectionState.WritingResponse;
    write_connection_response(slot, config, summary);
    return true;
}

fn write_simple_response(
    response: HttpResponse&,
    status:   i32
) {
    response.status = status;
    response.headers.clear();
    response.body.clear();
    set_header(response, "Content-Type", "text/plain");
    set_header(response, "Connection", "close");
    set_body(response, http_reason_phrase(status));
}

fn parse_and_respond<HandlerF>(
    slot:    ConnectionSlot&,
    config:  const EventLoopConfig&,
    summary: EventLoopSummary&
) -> bool {
    var request = HttpRequest {
        method: HttpMethod.Get,
        target: "",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };
    let result = parse_request(slot.request_buffer[0..slot.request_len], request);
    if result.status == ParseStatus.Ok {
        slot.state = ConnectionState.RequestReady;
        var response = new_response(200);
        set_header(response, "Content-Type", "text/plain");
        set_header(response, "Connection", "close");
        slot.state = ConnectionState.Processing;
        let handled = HandlerF(request, response);
        if !handled {
            summary.handler_failures += 1;
            write_simple_response(response, 500);
        }
        begin_writing_response(slot, response, request.method, config, summary);
        return true;
    }
    if result.status == ParseStatus.Error {
        let status = parse_error_status(result.error);
        summary.parse_error_responses += 1;
        var response = new_response(status);
        write_simple_response(response, status);
        begin_writing_response(slot, response, HttpMethod.Get, config, summary);
        return true;
    }
    if slot.request_len >= config.max_request_len {
        summary.parse_error_responses += 1;
        var response = new_response(413);
        write_simple_response(response, 413);
        begin_writing_response(slot, response, HttpMethod.Get, config, summary);
        return true;
    }
    return false;
}

fn read_available_slot<HandlerF>(
    slot:    ConnectionSlot&,
    config:  const EventLoopConfig&,
    summary: EventLoopSummary&
) {
    while slot.state == ConnectionState.ReadingRequest {
        if slot.request_len >= config.max_request_len {
            parse_and_respond(slot, config, summary, HandlerF);
            return;
        }
        var recv_error: i64 = 0;
        let received = event_recv(
            slot.handle,
            slot.request_buffer[slot.request_len..config.max_request_len],
            recv_error,
        );
        if received < 0 {
            if recv_error == EVENT_ERROR_WOULD_BLOCK {
                return;
            }
            if recv_error == EVENT_ERROR_INTERRUPTED {
                continue;
            }
            summary.receive_errors += 1;
            close_connection_slot(slot, summary);
            return;
        }
        if received == 0 {
            summary.peer_disconnects += 1;
            close_connection_slot(slot, summary);
            return;
        }
        slot.request_len += received;
        if parse_and_respond(slot, config, summary, HandlerF) {
            return;
        }
    }
}
