#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <winsock2.h>
#include <windows.h>

#define LOADGEN_MAX_CONNECTIONS 512
#define LOADGEN_REQUEST_CAP 32768
#define LOADGEN_HEAD_CAP 512
#define LOADGEN_MAX_LATENCY_SAMPLES 1000000

enum ConnectionState {
    STATE_FREE = 0,
    STATE_RECEIVING = 1
};

typedef struct {
    SOCKET socket_handle;
    int state;
    int64_t started_ns;
    int64_t deadline_ns;
    char request[LOADGEN_REQUEST_CAP];
    int request_len;
    int request_sent;
    char response_head[LOADGEN_HEAD_CAP];
    int response_head_len;
    int64_t response_bytes;
    int timed_out;
} ConnectionSlot;

typedef struct {
    int64_t attempted;
    int64_t completed;
    int64_t successful;
    int64_t http_errors;
    int64_t connection_failures;
    int64_t timeouts;
    int64_t protocol_failures;
    int64_t bytes_sent;
    int64_t bytes_received;
    int64_t latency_sum_ns;
    int64_t latency_samples_total;
    int64_t *latency_samples;
    int latency_sample_count;
    int latency_sample_cap;
    uint64_t rng_state;
    int expected_status;
    int collect;
    int max_active;
    int64_t first_event_ns;
    int64_t last_event_ns;
} PhaseStats;

typedef struct {
    int port;
    int connections;
    int64_t target_requests;
    int64_t duration_ms;
    int timeout_ms;
    int expected_status;
    int rcvbuf;
    const char *method;
    const char *path;
    int header_count;
    int body_bytes;
    uint32_t target_address;
} LoadConfig;

static LARGE_INTEGER qpc_frequency;

static int64_t now_ns(void) {
    LARGE_INTEGER counter;
    QueryPerformanceCounter(&counter);
    int64_t seconds = counter.QuadPart / qpc_frequency.QuadPart;
    int64_t remainder = counter.QuadPart % qpc_frequency.QuadPart;
    return seconds * 1000000000LL + (remainder * 1000000000LL) / qpc_frequency.QuadPart;
}

static double ns_to_ms(int64_t ns) {
    return (double)ns / 1000000.0;
}

static int parse_int_arg(const char *text, int64_t *out_value) {
    char *end = NULL;
    long long value = strtoll(text, &end, 10);
    if (end == text || *end != '\0' || value < 0) {
        return 0;
    }
    *out_value = (int64_t)value;
    return 1;
}

static int set_nonblocking(SOCKET socket_handle) {
    u_long enabled = 1;
    return ioctlsocket(socket_handle, FIONBIO, &enabled) == 0;
}

static int build_request(const LoadConfig *config, char *out, int capacity) {
    int length = 0;
    int written = snprintf(
        out,
        (size_t)capacity,
        "%s %s HTTP/1.1\r\nHost: localhost\r\n",
        config->method,
        config->path
    );
    if (written < 0) {
        return -1;
    }
    length = written;
    for (int i = 0; i < config->header_count; i++) {
        written = snprintf(
            out + length,
            (size_t)(capacity - length),
            "X-Bench-%d: value-%d\r\n",
            i,
            i
        );
        if (written < 0) {
            return -1;
        }
        length += written;
        if (length >= capacity) {
            return -1;
        }
    }
    if (config->body_bytes > 0) {
        written = snprintf(
            out + length,
            (size_t)(capacity - length),
            "Content-Type: application/octet-stream\r\nContent-Length: %d\r\n",
            config->body_bytes
        );
        if (written < 0) {
            return -1;
        }
        length += written;
    }
    if (length + 2 + config->body_bytes >= capacity) {
        return -1;
    }
    out[length++] = '\r';
    out[length++] = '\n';
    for (int i = 0; i < config->body_bytes; i++) {
        out[length++] = (char)('a' + (i % 26));
    }
    return length;
}

static void reset_stats(PhaseStats *stats, int expected_status, int collect) {
    memset(stats, 0, sizeof(*stats));
    stats->expected_status = expected_status;
    stats->collect = collect;
    stats->rng_state = 0x9E3779B97F4A7C15ULL;
}

static void free_stats(PhaseStats *stats) {
    if (stats->latency_samples != NULL) {
        free(stats->latency_samples);
        stats->latency_samples = NULL;
    }
}

static void add_latency_sample(PhaseStats *stats, int64_t sample) {
    stats->latency_samples_total += 1;
    stats->latency_sum_ns += sample;
    if (!stats->collect) {
        return;
    }
    if (stats->latency_sample_count < LOADGEN_MAX_LATENCY_SAMPLES) {
        if (stats->latency_sample_count >= stats->latency_sample_cap) {
            int new_cap = stats->latency_sample_cap == 0 ? 4096 : stats->latency_sample_cap * 2;
            if (new_cap > LOADGEN_MAX_LATENCY_SAMPLES) {
                new_cap = LOADGEN_MAX_LATENCY_SAMPLES;
            }
            int64_t *grown = (int64_t *)realloc(
                stats->latency_samples,
                (size_t)new_cap * sizeof(int64_t)
            );
            if (grown == NULL) {
                return;
            }
            stats->latency_samples = grown;
            stats->latency_sample_cap = new_cap;
        }
        stats->latency_samples[stats->latency_sample_count++] = sample;
    } else {
        stats->rng_state ^= stats->rng_state << 13;
        stats->rng_state ^= stats->rng_state >> 7;
        stats->rng_state ^= stats->rng_state << 17;
        uint64_t index = stats->rng_state % (uint64_t)stats->latency_samples_total;
        if (index < (uint64_t)stats->latency_sample_count) {
            stats->latency_samples[index] = sample;
        }
    }
}

static int compare_i64(const void *left, const void *right) {
    int64_t a = *(const int64_t *)left;
    int64_t b = *(const int64_t *)right;
    if (a < b) {
        return -1;
    }
    if (a > b) {
        return 1;
    }
    return 0;
}

static double percentile_ns(const int64_t *values, int count, double percentile) {
    if (count <= 0) {
        return 0.0;
    }
    int index = (int)((percentile / 100.0) * (double)count + 0.999999) - 1;
    if (index < 0) {
        index = 0;
    }
    if (index >= count) {
        index = count - 1;
    }
    return (double)values[index];
}

static int response_status(const char *response, int length) {
    if (length < 12 || memcmp(response, "HTTP/1.1 ", 9) != 0) {
        return 0;
    }
    if (response[9] < '0' || response[9] > '9' ||
        response[10] < '0' || response[10] > '9' ||
        response[11] < '0' || response[11] > '9') {
        return 0;
    }
    return (response[9] - '0') * 100 + (response[10] - '0') * 10 + (response[11] - '0');
}

static int validate_response(ConnectionSlot *slot, int *out_status) {
    int status = response_status(slot->response_head, slot->response_head_len);
    *out_status = status;
    if (status == 0) {
        return 0;
    }
    int header_end = -1;
    for (int i = 0; i + 3 < slot->response_head_len; i++) {
        if (slot->response_head[i] == '\r' && slot->response_head[i + 1] == '\n' &&
            slot->response_head[i + 2] == '\r' && slot->response_head[i + 3] == '\n') {
            header_end = i;
            break;
        }
    }
    if (header_end < 0) {
        return 0;
    }
    int content_length = -1;
    int line_start = 0;
    while (line_start < header_end) {
        int line_end = line_start;
        while (line_end < header_end &&
               !(slot->response_head[line_end] == '\r' && slot->response_head[line_end + 1] == '\n')) {
            line_end++;
        }
        const char *prefix = "Content-Length: ";
        int prefix_len = (int)strlen(prefix);
        if (line_end - line_start > prefix_len &&
            memcmp(slot->response_head + line_start, prefix, (size_t)prefix_len) == 0) {
            int value = 0;
            int digits = 0;
            for (int i = line_start + prefix_len; i < line_end; i++) {
                if (slot->response_head[i] < '0' || slot->response_head[i] > '9') {
                    return 0;
                }
                value = value * 10 + (slot->response_head[i] - '0');
                digits++;
            }
            if (digits == 0) {
                return 0;
            }
            content_length = value;
            break;
        }
        line_start = line_end + 2;
    }
    if (content_length < 0) {
        return 0;
    }
    return slot->response_bytes == (int64_t)(header_end + 4 + content_length);
}

static void close_slot(ConnectionSlot *slot) {
    if (slot->socket_handle != INVALID_SOCKET) {
        closesocket(slot->socket_handle);
        slot->socket_handle = INVALID_SOCKET;
    }
    slot->state = STATE_FREE;
}

static int start_slot(
    ConnectionSlot *slot,
    const LoadConfig *config,
    const char *request,
    int request_len,
    int64_t started_ns,
    int64_t now,
    PhaseStats *stats
) {
    SOCKET socket_handle = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (socket_handle == INVALID_SOCKET) {
        return 0;
    }
    if (config->rcvbuf > 0) {
        setsockopt(
            socket_handle,
            SOL_SOCKET,
            SO_RCVBUF,
            (const char *)&config->rcvbuf,
            (int)sizeof(config->rcvbuf)
        );
    }
    struct linger linger_option;
    linger_option.l_onoff = 0;
    linger_option.l_linger = 0;
    setsockopt(
        socket_handle,
        SOL_SOCKET,
        SO_LINGER,
        (const char *)&linger_option,
        (int)sizeof(linger_option)
    );
    struct sockaddr_in target;
    memset(&target, 0, sizeof(target));
    target.sin_family = AF_INET;
    target.sin_addr.s_addr = htonl(config->target_address);
    target.sin_port = htons((u_short)config->port);
    int result = connect(
        socket_handle,
        (const struct sockaddr *)&target,
        (int)sizeof(target)
    );
    if (result != 0) {
        closesocket(socket_handle);
        return 0;
    }
    /*
     * Enqueue the full request while the socket is still blocking so the
     * sequential server can finish each accepted connection and drain the
     * listen backlog. A nonblocking loopback connect completion can be
     * deferred by Winsock select/poll for one timer tick.
     */
    int sent_total = 0;
    while (sent_total < request_len) {
        int sent = send(
            socket_handle,
            request + sent_total,
            request_len - sent_total,
            0
        );
        if (sent <= 0) {
            closesocket(socket_handle);
            return 0;
        }
        stats->bytes_sent += sent;
        sent_total += sent;
    }
    if (!set_nonblocking(socket_handle)) {
        closesocket(socket_handle);
        return 0;
    }
    slot->socket_handle = socket_handle;
    slot->state = STATE_RECEIVING;
    slot->started_ns = started_ns;
    slot->deadline_ns = now + (int64_t)config->timeout_ms * 1000000LL;
    slot->request_len = request_len;
    memcpy(slot->request, request, (size_t)request_len);
    slot->request_sent = sent_total;
    slot->response_head_len = 0;
    slot->response_bytes = 0;
    slot->timed_out = 0;
    return 1;
}

static int slot_receive(ConnectionSlot *slot, PhaseStats *stats) {
    for (;;) {
        char scratch[4096];
        int received = recv(slot->socket_handle, scratch, (int)sizeof(scratch), 0);
        if (received == SOCKET_ERROR) {
            int error_code = WSAGetLastError();
            if (error_code == WSAEINTR) {
                continue;
            }
            if (error_code == WSAEWOULDBLOCK) {
                return 1;
            }
            stats->connection_failures += 1;
            return 0;
        }
        if (received == 0) {
            return 2;
        }
        stats->bytes_received += received;
        slot->response_bytes += received;
        if (slot->response_head_len < LOADGEN_HEAD_CAP) {
            int copy_len = received;
            if (slot->response_head_len + copy_len > LOADGEN_HEAD_CAP) {
                copy_len = LOADGEN_HEAD_CAP - slot->response_head_len;
            }
            memcpy(
                slot->response_head + slot->response_head_len,
                scratch,
                (size_t)copy_len
            );
            slot->response_head_len += copy_len;
        }
    }
}

static void finish_slot(
    ConnectionSlot *slot,
    PhaseStats *stats,
    int64_t now,
    int outcome,
    int64_t started_phase_ns
) {
    int64_t elapsed = now - slot->started_ns;
    if (stats->first_event_ns == 0) {
        stats->first_event_ns = now;
    }
    if (outcome == 2) {
        int status = 0;
        if (validate_response(slot, &status)) {
            stats->completed += 1;
            if (status == stats->expected_status) {
                stats->successful += 1;
            } else {
                stats->http_errors += 1;
            }
            add_latency_sample(stats, elapsed);
        } else {
            stats->protocol_failures += 1;
        }
    } else if (outcome == 3) {
        stats->timeouts += 1;
    }
    stats->last_event_ns = now;
    (void)started_phase_ns;
    close_slot(slot);
}

static int run_phase(
    const LoadConfig *config,
    const char *request,
    int request_len,
    int64_t max_requests,
    int64_t duration_ms,
    int collect,
    PhaseStats *stats
) {
    reset_stats(stats, config->expected_status, collect);
    ConnectionSlot *slots = (ConnectionSlot *)calloc(
        (size_t)config->connections,
        sizeof(ConnectionSlot)
    );
    if (slots == NULL) {
        return 0;
    }
    WSAPOLLFD *pollfds = (WSAPOLLFD *)calloc(
        (size_t)config->connections,
        sizeof(WSAPOLLFD)
    );
    int *poll_slots = (int *)calloc(
        (size_t)config->connections,
        sizeof(int)
    );
    if (pollfds == NULL || poll_slots == NULL) {
        free(pollfds);
        free(poll_slots);
        free(slots);
        return 0;
    }
    for (int i = 0; i < config->connections; i++) {
        slots[i].socket_handle = INVALID_SOCKET;
        slots[i].state = STATE_FREE;
    }
    int64_t phase_start = now_ns();
    int64_t phase_deadline_ns = duration_ms > 0
        ? phase_start + duration_ms * 1000000LL
        : 0;
    int64_t attempted_limit = max_requests;
    int64_t issued = 0;
    int active = 0;
    int issuing = 1;
    int64_t last_progress_ns = phase_start;
    int ok = 1;

    for (;;) {
        int64_t now = now_ns();
        if (duration_ms > 0 && now >= phase_deadline_ns) {
            issuing = 0;
        }
        if (attempted_limit > 0 && issued >= attempted_limit) {
            issuing = 0;
        }
        if (issuing) {
            for (int i = 0; i < config->connections; i++) {
                if (!issuing) {
                    break;
                }
                if (slots[i].state != STATE_FREE) {
                    continue;
                }
                if (attempted_limit > 0 && issued >= attempted_limit) {
                    issuing = 0;
                    break;
                }
                stats->attempted += 1;
                issued += 1;
                if (!start_slot(&slots[i], config, request, request_len, now, now, stats)) {
                    stats->connection_failures += 1;
                    stats->attempted -= 1;
                    issued -= 1;
                    if (attempted_limit > 0) {
                        /* A failed socket creation still counts as an attempted request. */
                        stats->attempted += 1;
                        issued += 1;
                    }
                    continue;
                }
                active += 1;
                if (active > stats->max_active) {
                    stats->max_active = active;
                }
                if (stats->first_event_ns == 0) {
                    stats->first_event_ns = now;
                }
            }
        }
        if (!issuing && active == 0) {
            break;
        }
        if (active == 0) {
            last_progress_ns = now;
            continue;
        }

        int poll_count = 0;
        int64_t nearest_deadline = 0;
        for (int i = 0; i < config->connections; i++) {
            if (slots[i].state == STATE_FREE) {
                continue;
            }
            pollfds[poll_count].fd = slots[i].socket_handle;
            pollfds[poll_count].events = POLLRDNORM;
            pollfds[poll_count].revents = 0;
            poll_slots[poll_count] = i;
            poll_count += 1;
            if (nearest_deadline == 0 || slots[i].deadline_ns < nearest_deadline) {
                nearest_deadline = slots[i].deadline_ns;
            }
        }
        int64_t wait_ns = 1000000LL;
        if (nearest_deadline > 0 && nearest_deadline - now < wait_ns) {
            wait_ns = nearest_deadline - now;
        }
        if (wait_ns < 0) {
            wait_ns = 0;
        }
        int timeout_ms = (int)((wait_ns + 999999LL) / 1000000LL);
        int selected = WSAPoll(pollfds, (ULONG)poll_count, timeout_ms);
        if (selected == SOCKET_ERROR) {
            int error_code = WSAGetLastError();
            if (error_code == WSAEINTR) {
                continue;
            }
            ok = 0;
            break;
        }
        now = now_ns();
        if (selected > 0) {
            for (int k = 0; k < poll_count; k++) {
                if (pollfds[k].revents == 0) {
                    continue;
                }
                int i = poll_slots[k];
                if (slots[i].state == STATE_FREE) {
                    continue;
                }
                int outcome = slot_receive(&slots[i], stats);
                if (outcome == 0) {
                    close_slot(&slots[i]);
                    active -= 1;
                    continue;
                }
                if (outcome == 2) {
                    finish_slot(&slots[i], stats, now, 2, phase_start);
                    active -= 1;
                    continue;
                }
            }
        }
        for (int i = 0; i < config->connections; i++) {
            if (slots[i].state == STATE_FREE) {
                continue;
            }
            if (now >= slots[i].deadline_ns) {
                slots[i].timed_out = 1;
                finish_slot(&slots[i], stats, now, 3, phase_start);
                active -= 1;
            }
        }
        if (now - last_progress_ns > 1000000000LL) {
            last_progress_ns = now;
        }
    }
    if (ok == 0) {
        for (int i = 0; i < config->connections; i++) {
            if (slots[i].state != STATE_FREE) {
                close_slot(&slots[i]);
            }
        }
    }
    free(slots);
    free(pollfds);
    free(poll_slots);
    if (stats->last_event_ns < phase_start) {
        stats->last_event_ns = now_ns();
    }
    return ok;
}

static void print_phase_result(
    const LoadConfig *config,
    const PhaseStats *measure,
    int64_t elapsed_ns,
    int warmup_ok
) {
    int64_t *sorted = NULL;
    double p50 = 0.0;
    double p90 = 0.0;
    double p95 = 0.0;
    double p99 = 0.0;
    double max_ms = 0.0;
    if (measure->latency_sample_count > 0) {
        sorted = (int64_t *)malloc((size_t)measure->latency_sample_count * sizeof(int64_t));
        if (sorted != NULL) {
            memcpy(
                sorted,
                measure->latency_samples,
                (size_t)measure->latency_sample_count * sizeof(int64_t)
            );
            qsort(sorted, (size_t)measure->latency_sample_count, sizeof(int64_t), compare_i64);
            p50 = ns_to_ms((int64_t)percentile_ns(sorted, measure->latency_sample_count, 50.0));
            p90 = ns_to_ms((int64_t)percentile_ns(sorted, measure->latency_sample_count, 90.0));
            p95 = ns_to_ms((int64_t)percentile_ns(sorted, measure->latency_sample_count, 95.0));
            p99 = ns_to_ms((int64_t)percentile_ns(sorted, measure->latency_sample_count, 99.0));
            max_ms = ns_to_ms(sorted[measure->latency_sample_count - 1]);
            free(sorted);
        }
    }
    double elapsed_ms = ns_to_ms(elapsed_ns);
    double elapsed_seconds = elapsed_ms / 1000.0;
    if (elapsed_seconds <= 0.0) {
        elapsed_seconds = 0.000001;
    }
    double avg_ms = measure->completed > 0
        ? ns_to_ms(measure->latency_sum_ns) / (double)measure->completed
        : 0.0;
    printf(
        "{\"method\":\"%s\",\"path\":\"%s\",\"connections\":%d,"
        "\"max_active_connections\":%d,"
        "\"target_requests\":%lld,\"duration_ms\":%lld,"
        "\"attempted\":%lld,\"completed\":%lld,\"successful\":%lld,"
        "\"http_errors\":%lld,\"connection_failures\":%lld,\"timeouts\":%lld,"
        "\"protocol_failures\":%lld,\"elapsed_ms\":%.3f,"
        "\"throughput_rps\":%.3f,\"completed_rps\":%.3f,"
        "\"bytes_sent\":%lld,\"bytes_received\":%lld,"
        "\"latency_avg_ms\":%.3f,\"p50_ms\":%.3f,\"p90_ms\":%.3f,"
        "\"p95_ms\":%.3f,\"p99_ms\":%.3f,\"max_ms\":%.3f,"
        "\"latency_samples\":%d,\"latency_samples_total\":%lld,"
        "\"latency_reservoir\":%s,\"warmup_ok\":%s}\n",
        config->method,
        config->path,
        config->connections,
        measure->max_active,
        (long long)config->target_requests,
        (long long)config->duration_ms,
        (long long)measure->attempted,
        (long long)measure->completed,
        (long long)measure->successful,
        (long long)measure->http_errors,
        (long long)measure->connection_failures,
        (long long)measure->timeouts,
        (long long)measure->protocol_failures,
        elapsed_ms,
        (double)measure->completed / elapsed_seconds,
        (double)measure->successful / elapsed_seconds,
        (long long)measure->bytes_sent,
        (long long)measure->bytes_received,
        avg_ms,
        p50,
        p90,
        p95,
        p99,
        max_ms,
        measure->latency_sample_count,
        (long long)measure->latency_samples_total,
        measure->latency_samples_total > LOADGEN_MAX_LATENCY_SAMPLES ? "true" : "false",
        warmup_ok ? "true" : "false"
    );
    fflush(stdout);
}

int main(int argc, char **argv) {
    QueryPerformanceFrequency(&qpc_frequency);
    LoadConfig config;
    memset(&config, 0, sizeof(config));
    config.port = 18200;
    config.connections = 1;
    config.timeout_ms = 5000;
    config.expected_status = 200;
    config.method = "GET";
    config.path = "/plain";
    config.target_address = 0x7F000001u;
    int64_t requests = 1000;
    int64_t duration_ms = 0;
    int64_t warmup_ms = 500;
    int64_t warmup_requests = 100;

    for (int i = 1; i < argc; i++) {
        int64_t value = 0;
        if (strcmp(argv[i], "--port") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            config.port = (int)value;
            i++;
        } else if (strcmp(argv[i], "--path") == 0 && i + 1 < argc) {
            config.path = argv[i + 1];
            i++;
        } else if (strcmp(argv[i], "--method") == 0 && i + 1 < argc) {
            config.method = argv[i + 1];
            i++;
        } else if (strcmp(argv[i], "--connections") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            config.connections = (int)value;
            i++;
        } else if (strcmp(argv[i], "--requests") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            requests = value;
            i++;
        } else if (strcmp(argv[i], "--duration-ms") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            duration_ms = value;
            i++;
        } else if (strcmp(argv[i], "--warmup-ms") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            warmup_ms = value;
            i++;
        } else if (strcmp(argv[i], "--warmup-requests") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            warmup_requests = value;
            i++;
        } else if (strcmp(argv[i], "--timeout-ms") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            config.timeout_ms = (int)value;
            i++;
        } else if (strcmp(argv[i], "--expected-status") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            config.expected_status = (int)value;
            i++;
        } else if (strcmp(argv[i], "--header-count") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            config.header_count = (int)value;
            i++;
        } else if (strcmp(argv[i], "--body-bytes") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            config.body_bytes = (int)value;
            i++;
        } else if (strcmp(argv[i], "--rcvbuf") == 0 && i + 1 < argc && parse_int_arg(argv[i + 1], &value)) {
            config.rcvbuf = (int)value;
            i++;
        } else {
            fprintf(stderr, "unknown or invalid argument: %s\n", argv[i]);
            return 2;
        }
    }
    if (config.port <= 0 || config.port > 65535 ||
        config.connections < 1 || config.connections > LOADGEN_MAX_CONNECTIONS ||
        config.timeout_ms < 1 || config.header_count < 0 || config.body_bytes < 0 ||
        (requests <= 0 && duration_ms <= 0)) {
        fprintf(stderr, "invalid loadgen arguments\n");
        return 2;
    }
    config.target_requests = duration_ms > 0 ? 0 : requests;
    config.duration_ms = duration_ms;

    WSADATA wsa_data;
    int startup = WSAStartup(MAKEWORD(2, 2), &wsa_data);
    if (startup != 0) {
        fprintf(stderr, "WSAStartup failed: %d\n", startup);
        return 1;
    }
    char request[LOADGEN_REQUEST_CAP];
    int request_len = build_request(&config, request, LOADGEN_REQUEST_CAP);
    if (request_len <= 0) {
        fprintf(stderr, "request construction failed\n");
        WSACleanup();
        return 2;
    }

    PhaseStats warmup_stats;
    PhaseStats measure_stats;
    int warmup_ok = 1;
    if ((duration_ms > 0 && warmup_ms > 0) || (duration_ms <= 0 && warmup_requests > 0)) {
        if (duration_ms > 0) {
            warmup_ok = run_phase(
                &config,
                request,
                request_len,
                0,
                warmup_ms,
                0,
                &warmup_stats
            );
        } else {
            warmup_ok = run_phase(
                &config,
                request,
                request_len,
                warmup_requests,
                0,
                0,
                &warmup_stats
            );
        }
        free_stats(&warmup_stats);
    }
    int64_t measure_start = now_ns();
    int measure_ok = run_phase(
        &config,
        request,
        request_len,
        duration_ms > 0 ? 0 : requests,
        duration_ms,
        1,
        &measure_stats
    );
    int64_t elapsed_ns = now_ns() - measure_start;
    int exit_code = 0;
    if (!measure_ok || !warmup_ok) {
        exit_code = 1;
    } else if (measure_stats.successful != measure_stats.completed ||
               measure_stats.http_errors > 0 ||
               measure_stats.connection_failures > 0 ||
               measure_stats.timeouts > 0 ||
               measure_stats.protocol_failures > 0 ||
               measure_stats.completed != measure_stats.attempted) {
        exit_code = 3;
    }
    print_phase_result(&config, &measure_stats, elapsed_ns, warmup_ok);
    free_stats(&measure_stats);
    WSACleanup();
    return exit_code;
}
