import feather from "../../src";
import connection;

fn sweep_event_deadlines(
    slots:     ConnectionSlot[EVENT_MAX_CONNECTIONS]&,
    capacity:  i64,
    summary:   EventLoopSummary&,
    now_ms:    i64
) {
    for i in capacity {
        let state = slots[i].state;
        if state == ConnectionState.ReadingRequest {
            let deadline = slots[i].request_deadline_ms;
            if deadline > 0 && now_ms >= deadline {
                summary.request_deadline_closes += 1;
                close_connection_slot(slots[i], summary);
            }
        } else if state == ConnectionState.WritingResponse {
            let deadline = slots[i].response_deadline_ms;
            if deadline > 0 && now_ms >= deadline {
                summary.response_deadline_closes += 1;
                close_connection_slot(slots[i], summary);
            }
        }
    }
}

fn reject_overflow_connection(handle: u64, summary: EventLoopSummary&) {
    var close_error: i64 = 0;
    if !event_close(handle, close_error) {
        summary.close_errors += 1;
    }
    summary.rejected_connections += 1;
    summary.closed_connections += 1;
}

fn find_free_connection_slot(
    slots:    ConnectionSlot[EVENT_MAX_CONNECTIONS]&,
    capacity: i64
) -> i64 {
    for i in capacity {
        if slots[i].state == ConnectionState.Free {
            return i;
        }
    }
    return -1;
}

fn accept_pending_connections(
    listener: u64,
    slots:    ConnectionSlot[EVENT_MAX_CONNECTIONS]&,
    config:   const EventLoopConfig&,
    summary:  EventLoopSummary&,
    out_error: i64&
) -> bool {
    out_error = 0;
    var accepted_this_tick = 0;
    while accepted_this_tick < EVENT_ACCEPT_BATCH {
        var handle: u64 = 0;
        var accept_error: i64 = 0;
        let outcome = event_accept(listener, handle, accept_error);
        if outcome == 0 {
            return true;
        }
        if outcome < 0 {
            if accept_error == EVENT_ERROR_INTERRUPTED {
                continue;
            }
            summary.accept_errors += 1;
            out_error = accept_error;
            return false;
        }
        accepted_this_tick += 1;
        summary.accepted_connections += 1;
        let slot_index = find_free_connection_slot(slots, config.capacity);
        if slot_index < 0 {
            reject_overflow_connection(handle, summary);
            continue;
        }
        if config.test_send_buffer_bytes > 0 {
            var buffer_error: i64 = 0;
            if !event_set_send_buffer(
                handle,
                config.test_send_buffer_bytes as i32,
                buffer_error,
            ) {
                var close_error: i64 = 0;
                if !event_close(handle, close_error) {
                    summary.close_errors += 1;
                }
                summary.closed_connections += 1;
                summary.accept_errors += 1;
                out_error = buffer_error;
                return false;
            }
        }
        var deadline_ms: i64 = 0;
        if config.request_timeout_ms > 0 {
            deadline_ms = event_now_ms() + config.request_timeout_ms;
        }
        start_connection_slot(
            slots[slot_index],
            handle,
            config.max_request_len,
            deadline_ms,
        );
    }
    return true;
}

fn compute_poll_timeout(
    config:        const EventLoopConfig&,
    slots:         ConnectionSlot[EVENT_MAX_CONNECTIONS]&,
    now_ms:        i64,
    started_ms:    i64,
    max_runtime_ms: i64
) -> i64 {
    var wait_ms = config.poll_interval_ms;
    for i in config.capacity {
        if slots[i].state == ConnectionState.ReadingRequest {
            let deadline = slots[i].request_deadline_ms;
            if deadline > 0 {
                let remaining = deadline - now_ms;
                if remaining < wait_ms {
                    wait_ms = remaining;
                }
            }
        } else if slots[i].state == ConnectionState.WritingResponse {
            let deadline = slots[i].response_deadline_ms;
            if deadline > 0 {
                let remaining = deadline - now_ms;
                if remaining < wait_ms {
                    wait_ms = remaining;
                }
            }
        }
    }
    if max_runtime_ms > 0 {
        let remaining_runtime = max_runtime_ms - (now_ms - started_ms);
        if remaining_runtime < wait_ms {
            wait_ms = remaining_runtime;
        }
    }
    if wait_ms < 0 {
        return 0;
    }
    return wait_ms;
}

fn run_event_loop<HandlerF>(
    listener:        u64,
    config:          const EventLoopConfig&,
    max_requests:    i64,
    max_runtime_ms:  i64,
    summary_out:     EventLoopSummary&,
    out_error:       i64&
) -> bool {
    out_error = 0;
    reset_event_loop_summary(summary_out);

    let config_error = validate_event_loop_config(config);
    if config_error != 0 {
        out_error = config_error;
        return false;
    }
    if max_requests < 0 || max_runtime_ms < 0 {
        out_error = EVENT_ERROR_INVALID_ARGUMENT;
        return false;
    }

    var slots: ConnectionSlot[EVENT_MAX_CONNECTIONS] = [new_connection_slot(); EVENT_MAX_CONNECTIONS];
    let started_ms = event_now_ms();
    var ok = true;

    while true {
        let now_ms = event_now_ms();
        if max_runtime_ms > 0 && now_ms - started_ms >= max_runtime_ms {
            break;
        }
        if max_requests > 0 && summary_out.completed_requests >= max_requests {
            break;
        }
        sweep_event_deadlines(slots, config.capacity, summary_out, now_ms);
        if max_requests > 0 && summary_out.completed_requests >= max_requests {
            break;
        }

        var handles: u64[..EVENT_MAX_POLL_HANDLES] = [];
        var interest: u8[..EVENT_MAX_POLL_HANDLES] = [];
        var active_slots: i64[..EVENT_MAX_CONNECTIONS] = [];
        handles.push(listener);
        interest.push(EVENT_FLAG_READABLE);
        for i in config.capacity {
            let state = slots[i].state;
            if state == ConnectionState.ReadingRequest {
                handles.push(slots[i].handle);
                interest.push(EVENT_FLAG_READABLE);
                active_slots.push(i);
            } else if state == ConnectionState.WritingResponse {
                handles.push(slots[i].handle);
                interest.push(EVENT_FLAG_WRITABLE);
                active_slots.push(i);
            }
        }

        var readiness: u8[..EVENT_MAX_POLL_HANDLES] = [];
        readiness.resize(handles.len, 0);
        let wait_ms = compute_poll_timeout(
            config,
            slots,
            now_ms,
            started_ms,
            max_runtime_ms,
        );
        var ready_count: i64 = 0;
        var poll_error: i64 = 0;
        let polled = event_poll(
            handles,
            interest,
            readiness,
            wait_ms,
            ready_count,
            poll_error,
        );
        if !polled {
            if poll_error == EVENT_ERROR_INTERRUPTED {
                continue;
            }
            summary_out.poll_errors += 1;
            out_error = poll_error;
            ok = false;
            break;
        }
        summary_out.ticks += 1;

        if (readiness[0] & EVENT_FLAG_READABLE) != 0 {
            var accept_error: i64 = 0;
            if !accept_pending_connections(
                listener,
                slots,
                config,
                summary_out,
                accept_error,
            ) {
                out_error = accept_error;
                ok = false;
                break;
            }
        }

        var index: i64 = 0;
        while index < active_slots.len {
            let slot_index = active_slots[index];
            let bits = readiness[index + 1];
            let state = slots[slot_index].state;
            if state == ConnectionState.ReadingRequest &&
                (bits & EVENT_FLAG_READABLE) != 0 {
                read_available_slot(
                    slots[slot_index],
                    config,
                    summary_out,
                    HandlerF,
                );
            } else if state == ConnectionState.WritingResponse &&
                (bits & EVENT_FLAG_WRITABLE) != 0 {
                write_connection_response(
                    slots[slot_index],
                    config,
                    summary_out,
                );
            }
            index += 1;
        }
    }

    for i in config.capacity {
        if slots[i].state != ConnectionState.Free {
            close_connection_slot(slots[i], summary_out);
        }
    }
    var close_error: i64 = 0;
    if !event_close(listener, close_error) {
        summary_out.close_errors += 1;
        if out_error == 0 {
            out_error = close_error;
        }
    }
    return ok;
}
