#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#ifndef FD_SETSIZE
#define FD_SETSIZE 256
#endif

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <winsock2.h>
#include <windows.h>

static uint32_t client_target_address = 0;

static double now_ms(void) {
    LARGE_INTEGER frequency;
    LARGE_INTEGER counter;
    QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&counter);
    return ((double)counter.QuadPart * 1000.0) / (double)frequency.QuadPart;
}

static void sleep_ms(int ms) {
    if (ms > 0) {
        Sleep((DWORD)ms);
    }
}

static int set_nonblocking(SOCKET socket_handle) {
    u_long enabled = 1;
    return ioctlsocket(socket_handle, FIONBIO, &enabled) == 0;
}

static int wait_socket(SOCKET socket_handle, int for_write, int timeout_ms) {
    fd_set set;
    FD_ZERO(&set);
    FD_SET(socket_handle, &set);
    struct timeval timeout;
    timeout.tv_sec = timeout_ms / 1000;
    timeout.tv_usec = (timeout_ms % 1000) * 1000;
    int result;
    if (for_write) {
        result = select(0, NULL, &set, NULL, &timeout);
    } else {
        result = select(0, &set, NULL, NULL, &timeout);
    }
    if (result == SOCKET_ERROR) {
        return -1;
    }
    return result;
}

static SOCKET connect_loopback(int port, int timeout_ms, int rcvbuf, int *out_error) {
    *out_error = 0;
    SOCKET socket_handle = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (socket_handle == INVALID_SOCKET) {
        *out_error = WSAGetLastError();
        return INVALID_SOCKET;
    }
    if (rcvbuf > 0) {
        setsockopt(
            socket_handle,
            SOL_SOCKET,
            SO_RCVBUF,
            (const char *)&rcvbuf,
            (int)sizeof(rcvbuf)
        );
    }
    if (!set_nonblocking(socket_handle)) {
        *out_error = WSAGetLastError();
        closesocket(socket_handle);
        return INVALID_SOCKET;
    }

    struct sockaddr_in target;
    memset(&target, 0, sizeof(target));
    target.sin_family = AF_INET;
    target.sin_addr.s_addr = client_target_address;
    target.sin_port = htons((u_short)port);

    int result = connect(
        socket_handle,
        (const struct sockaddr *)&target,
        (int)sizeof(target)
    );
    if (result == SOCKET_ERROR) {
        int error_code = WSAGetLastError();
        if (error_code != WSAEWOULDBLOCK && error_code != WSAEINPROGRESS) {
            *out_error = error_code;
            closesocket(socket_handle);
            return INVALID_SOCKET;
        }
        int remaining = timeout_ms;
        for (;;) {
            int wait_result = wait_socket(socket_handle, 1, remaining);
            if (wait_result <= 0) {
                *out_error = wait_result == 0 ? WSAETIMEDOUT : WSAGetLastError();
                closesocket(socket_handle);
                return INVALID_SOCKET;
            }
            int socket_error = 0;
            int error_length = (int)sizeof(socket_error);
            if (getsockopt(
                socket_handle,
                SOL_SOCKET,
                SO_ERROR,
                (char *)&socket_error,
                &error_length
            ) == SOCKET_ERROR) {
                *out_error = WSAGetLastError();
                closesocket(socket_handle);
                return INVALID_SOCKET;
            }
            if (socket_error == 0) {
                break;
            }
            *out_error = socket_error;
            closesocket(socket_handle);
            return INVALID_SOCKET;
        }
    }
    return socket_handle;
}

static int send_all(SOCKET socket_handle, const char *data, int len, int timeout_ms, int *out_error) {
    *out_error = 0;
    int sent = 0;
    double deadline = now_ms() + (double)timeout_ms;
    while (sent < len) {
        int chunk = send(socket_handle, data + sent, len - sent, 0);
        if (chunk == SOCKET_ERROR) {
            int error_code = WSAGetLastError();
            if (error_code == WSAEINTR) {
                continue;
            }
            if (error_code != WSAEWOULDBLOCK) {
                *out_error = error_code;
                return 0;
            }
            int remaining = (int)(deadline - now_ms());
            if (remaining <= 0) {
                *out_error = WSAETIMEDOUT;
                return 0;
            }
            int wait_result = wait_socket(socket_handle, 1, remaining);
            if (wait_result <= 0) {
                *out_error = wait_result == 0 ? WSAETIMEDOUT : WSAGetLastError();
                return 0;
            }
            continue;
        }
        if (chunk == 0) {
            *out_error = WSAECONNRESET;
            return 0;
        }
        sent += chunk;
    }
    return 1;
}

static int recv_until_close(
    SOCKET socket_handle,
    char *out,
    int capacity,
    int timeout_ms,
    int *out_len,
    int *out_error
) {
    *out_len = 0;
    *out_error = 0;
    double deadline = now_ms() + (double)timeout_ms;
    char scratch[4096];
    for (;;) {
        char *target = out;
        int target_capacity = capacity;
        if (*out_len >= capacity) {
            target = scratch;
            target_capacity = (int)sizeof(scratch);
        } else {
            target = out + *out_len;
            target_capacity = capacity - *out_len;
        }
        if (target_capacity > (int)sizeof(scratch)) {
            target_capacity = (int)sizeof(scratch);
        }
        int received = recv(socket_handle, target, target_capacity, 0);
        if (received == SOCKET_ERROR) {
            int error_code = WSAGetLastError();
            if (error_code == WSAEINTR) {
                continue;
            }
            if (error_code != WSAEWOULDBLOCK) {
                *out_error = error_code;
                return 0;
            }
            int remaining = (int)(deadline - now_ms());
            if (remaining <= 0) {
                *out_error = WSAETIMEDOUT;
                return 0;
            }
            int wait_result = wait_socket(socket_handle, 0, remaining);
            if (wait_result <= 0) {
                *out_error = wait_result == 0 ? WSAETIMEDOUT : WSAGetLastError();
                return 0;
            }
            continue;
        }
        if (received == 0) {
            return 1;
        }
        *out_len += received;
    }
}

static int response_status(const char *response, int len) {
    if (len < 12 || memcmp(response, "HTTP/1.1 ", 9) != 0) {
        return 0;
    }
    if (response[9] < '0' || response[9] > '9' ||
        response[10] < '0' || response[10] > '9' ||
        response[11] < '0' || response[11] > '9') {
        return 0;
    }
    return (response[9] - '0') * 100 + (response[10] - '0') * 10 + (response[11] - '0');
}

static int response_is_complete(
    const char *response,
    int len,
    int *out_status,
    int *out_header_end,
    int *out_content_length,
    int *out_body_all_upper_b
) {
    *out_status = response_status(response, len);
    *out_header_end = -1;
    *out_content_length = -1;
    *out_body_all_upper_b = 0;
    int header_end = -1;
    for (int i = 0; i + 3 < len; i++) {
        if (response[i] == '\r' && response[i + 1] == '\n' &&
            response[i + 2] == '\r' && response[i + 3] == '\n') {
            header_end = i;
            break;
        }
    }
    if (header_end < 0) {
        return 0;
    }
    *out_header_end = header_end;
    int content_length = -1;
    int line_start = 0;
    while (line_start < header_end) {
        int line_end = line_start;
        while (line_end < header_end &&
               !(response[line_end] == '\r' && response[line_end + 1] == '\n')) {
            line_end++;
        }
        const char *prefix = "Content-Length: ";
        int prefix_len = (int)strlen(prefix);
        if (line_end - line_start > prefix_len &&
            memcmp(response + line_start, prefix, (size_t)prefix_len) == 0) {
            int value = 0;
            int digits = 0;
            for (int i = line_start + prefix_len; i < line_end; i++) {
                if (response[i] < '0' || response[i] > '9') {
                    return 0;
                }
                value = value * 10 + (response[i] - '0');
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
    *out_content_length = content_length;
    int body_start = header_end + 4;
    if (len != body_start + content_length) {
        return 0;
    }
    int all_b = 1;
    for (int i = body_start; i < len; i++) {
        if (response[i] != 'B') {
            all_b = 0;
            break;
        }
    }
    *out_body_all_upper_b = all_b;
    return *out_status == 200;
}

static int parse_port(const char *text, int *out_port) {
    char *end = NULL;
    long value = strtol(text, &end, 10);
    if (end == text || *end != '\0' || value < 0 || value > 65535) {
        return 0;
    }
    *out_port = (int)value;
    return 1;
}

static int parse_positive_int(const char *text, int *out_value) {
    char *end = NULL;
    long value = strtol(text, &end, 10);
    if (end == text || *end != '\0' || value < 0 || value > 1000000000L) {
        return 0;
    }
    *out_value = (int)value;
    return 1;
}

static int mode_request(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: request <port> <path> [delay_ms] [rcvbuf]\n");
        return 2;
    }
    int port = 0;
    int delay_ms = 0;
    int rcvbuf = 0;
    if (!parse_port(argv[1], &port)) {
        return 2;
    }
    if (argc > 3 && !parse_positive_int(argv[3], &delay_ms)) {
        return 2;
    }
    if (argc > 4 && !parse_positive_int(argv[4], &rcvbuf)) {
        return 2;
    }

    int error = 0;
    double started = now_ms();
    SOCKET socket_handle = connect_loopback(port, 5000, rcvbuf, &error);
    if (socket_handle == INVALID_SOCKET) {
        printf(
            "REQUEST path=%s connected=0 status=0 response_len=0 elapsed_ms=%.3f error=%d\n",
            argv[2],
            now_ms() - started,
            error
        );
        fflush(stdout);
        return 1;
    }

    char request[512];
    int request_len = snprintf(
        request,
        sizeof(request),
        "GET %s HTTP/1.1\r\nHost: localhost\r\n\r\n",
        argv[2]
    );
    if (!send_all(socket_handle, request, request_len, 5000, &error)) {
        closesocket(socket_handle);
        printf(
            "REQUEST path=%s connected=1 status=0 response_len=0 elapsed_ms=%.3f error=%d\n",
            argv[2],
            now_ms() - started,
            error
        );
        fflush(stdout);
        return 1;
    }
    if (delay_ms > 0) {
        printf("REQUEST_SENT path=%s\n", argv[2]);
        fflush(stdout);
        sleep_ms(delay_ms);
    }

    char response[32768];
    int response_len = 0;
    int read_ok = recv_until_close(
        socket_handle,
        response,
        (int)sizeof(response),
        5000 + delay_ms,
        &response_len,
        &error
    );
    closesocket(socket_handle);
    double elapsed = now_ms() - started;
    int status = read_ok ? response_status(response, response_len) : 0;
    printf(
        "REQUEST path=%s connected=1 status=%d response_len=%d elapsed_ms=%.3f error=%d read_ok=%d\n",
        argv[2],
        status,
        response_len,
        elapsed,
        error,
        read_ok
    );
    fflush(stdout);
    if (status != 200) {
        return 1;
    }
    return 0;
}

static int compare_double(const void *left, const void *right) {
    double a = *(const double *)left;
    double b = *(const double *)right;
    if (a < b) {
        return -1;
    }
    if (a > b) {
        return 1;
    }
    return 0;
}

static int mode_multi(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: multi <port> <clients> [path] [timeout_ms]\n");
        return 2;
    }
    int port = 0;
    int client_count = 0;
    int timeout_ms = 10000;
    if (!parse_port(argv[1], &port)) {
        return 2;
    }
    if (!parse_positive_int(argv[2], &client_count) || client_count < 1 || client_count > 200) {
        fprintf(stderr, "clients must be 1..200\n");
        return 2;
    }
    const char *path = argc > 3 ? argv[3] : "/fast";
    if (argc > 4 && (!parse_positive_int(argv[4], &timeout_ms) || timeout_ms < 100)) {
        return 2;
    }

    SOCKET *sockets = (SOCKET *)malloc((size_t)client_count * sizeof(SOCKET));
    unsigned char *connecting = (unsigned char *)calloc((size_t)client_count, 1);
    unsigned char *connected = (unsigned char *)calloc((size_t)client_count, 1);
    unsigned char *done = (unsigned char *)calloc((size_t)client_count, 1);
    char **responses = (char **)malloc((size_t)client_count * sizeof(char *));
    int *response_lengths = (int *)calloc((size_t)client_count, sizeof(int));
    double *completed_times = (double *)calloc((size_t)client_count, sizeof(double));
    int *errors = (int *)calloc((size_t)client_count, sizeof(int));
    if (!sockets || !connecting || !connected || !done || !responses ||
        !response_lengths || !completed_times || !errors) {
        fprintf(stderr, "allocation failed\n");
        return 1;
    }
    for (int i = 0; i < client_count; i++) {
        sockets[i] = INVALID_SOCKET;
        responses[i] = (char *)malloc(32768);
        if (!responses[i]) {
            fprintf(stderr, "allocation failed\n");
            return 1;
        }
    }

    struct sockaddr_in target;
    memset(&target, 0, sizeof(target));
    target.sin_family = AF_INET;
    target.sin_addr.s_addr = client_target_address;
    target.sin_port = htons((u_short)port);

    int connect_timeout_ms = 5000;
    int connecting_count = 0;
    double connect_started = now_ms();
    double connect_deadline = connect_started + (double)connect_timeout_ms;
    for (int i = 0; i < client_count; i++) {
        SOCKET socket_handle = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (socket_handle == INVALID_SOCKET) {
            errors[i] = WSAGetLastError();
            continue;
        }
        if (!set_nonblocking(socket_handle)) {
            errors[i] = WSAGetLastError();
            closesocket(socket_handle);
            continue;
        }
        int result = connect(
            socket_handle,
            (const struct sockaddr *)&target,
            (int)sizeof(target)
        );
        if (result == 0) {
            sockets[i] = socket_handle;
            connected[i] = 1;
            continue;
        }
        int error_code = WSAGetLastError();
        if (error_code == WSAEWOULDBLOCK || error_code == WSAEINPROGRESS) {
            sockets[i] = socket_handle;
            connecting[i] = 1;
            connecting_count += 1;
            continue;
        }
        errors[i] = error_code;
        closesocket(socket_handle);
    }

    while (connecting_count > 0) {
        int remaining = (int)(connect_deadline - now_ms());
        if (remaining <= 0) {
            break;
        }
        fd_set writefds;
        FD_ZERO(&writefds);
        for (int i = 0; i < client_count; i++) {
            if (connecting[i]) {
                FD_SET(sockets[i], &writefds);
            }
        }
        struct timeval timeout;
        timeout.tv_sec = remaining / 1000;
        timeout.tv_usec = (remaining % 1000) * 1000;
        int selected = select(0, NULL, &writefds, NULL, &timeout);
        if (selected == SOCKET_ERROR) {
            if (WSAGetLastError() == WSAEINTR) {
                continue;
            }
            break;
        }
        if (selected == 0) {
            break;
        }
        for (int i = 0; i < client_count; i++) {
            if (!connecting[i]) {
                continue;
            }
            if (!FD_ISSET(sockets[i], &writefds)) {
                continue;
            }
            int socket_error = 0;
            int error_length = (int)sizeof(socket_error);
            if (getsockopt(
                sockets[i],
                SOL_SOCKET,
                SO_ERROR,
                (char *)&socket_error,
                &error_length
            ) == SOCKET_ERROR) {
                socket_error = WSAGetLastError();
            }
            connecting[i] = 0;
            connecting_count -= 1;
            if (socket_error == 0) {
                connected[i] = 1;
            } else {
                errors[i] = socket_error;
                closesocket(sockets[i]);
                sockets[i] = INVALID_SOCKET;
            }
        }
    }
    for (int i = 0; i < client_count; i++) {
        if (connecting[i]) {
            connecting[i] = 0;
            errors[i] = WSAETIMEDOUT;
            closesocket(sockets[i]);
            sockets[i] = INVALID_SOCKET;
        }
    }

    int connected_count = 0;
    for (int i = 0; i < client_count; i++) {
        if (connected[i]) {
            connected_count += 1;
        }
    }

    char request[512];
    int request_len = snprintf(
        request,
        sizeof(request),
        "GET %s HTTP/1.1\r\nHost: localhost\r\n\r\n",
        path
    );
    double started = now_ms();
    for (int i = 0; i < client_count; i++) {
        if (!connected[i]) {
            continue;
        }
        int send_error = 0;
        if (!send_all(sockets[i], request, request_len, 5000, &send_error)) {
            errors[i] = send_error;
            connected[i] = 0;
            closesocket(sockets[i]);
            sockets[i] = INVALID_SOCKET;
        }
    }
    connected_count = 0;
    for (int i = 0; i < client_count; i++) {
        if (connected[i]) {
            connected_count += 1;
        }
    }

    double deadline = started + (double)timeout_ms;
    int active = connected_count;
    if (active > 0) {
        for (;;) {
            if (active == 0) {
                break;
            }
            int remaining = (int)(deadline - now_ms());
            if (remaining <= 0) {
                break;
            }
            fd_set readfds;
            FD_ZERO(&readfds);
            int watched = 0;
            for (int i = 0; i < client_count; i++) {
                if (connected[i] && !done[i]) {
                    FD_SET(sockets[i], &readfds);
                    watched += 1;
                }
            }
            if (watched == 0) {
                break;
            }
            struct timeval timeout;
            timeout.tv_sec = remaining / 1000;
            timeout.tv_usec = (remaining % 1000) * 1000;
            int selected = select(0, &readfds, NULL, NULL, &timeout);
            if (selected == SOCKET_ERROR) {
                if (WSAGetLastError() == WSAEINTR) {
                    continue;
                }
                break;
            }
            if (selected == 0) {
                break;
            }
            for (int i = 0; i < client_count; i++) {
                if (!connected[i] || done[i]) {
                    continue;
                }
                if (!FD_ISSET(sockets[i], &readfds)) {
                    continue;
                }
                int closed = 0;
                for (;;) {
                    char scratch[4096];
                    int capacity = 32768 - response_lengths[i];
                    char *target = scratch;
                    int target_capacity = (int)sizeof(scratch);
                    if (capacity > 0 && capacity >= (int)sizeof(scratch)) {
                        target = responses[i] + response_lengths[i];
                        target_capacity = (int)sizeof(scratch);
                    } else if (capacity > 0) {
                        target = responses[i] + response_lengths[i];
                        target_capacity = capacity;
                    }
                    int received = recv(sockets[i], target, target_capacity, 0);
                    if (received == SOCKET_ERROR) {
                        int error_code = WSAGetLastError();
                        if (error_code == WSAEWOULDBLOCK || error_code == WSAEINTR) {
                            break;
                        }
                        errors[i] = error_code;
                        closed = 1;
                        break;
                    }
                    if (received == 0) {
                        closed = 1;
                        break;
                    }
                    if (target == responses[i] + response_lengths[i]) {
                        response_lengths[i] += received;
                    } else {
                        response_lengths[i] += received;
                    }
                }
                if (closed) {
                    done[i] = 1;
                    active -= 1;
                    completed_times[i] = now_ms() - started;
                    closesocket(sockets[i]);
                    sockets[i] = INVALID_SOCKET;
                }
            }
        }
    }

    int completed = 0;
    int failed = 0;
    double *latencies = (double *)malloc((size_t)client_count * sizeof(double));
    if (!latencies) {
        return 1;
    }
    int latency_count = 0;
    for (int i = 0; i < client_count; i++) {
        if (done[i] && response_status(responses[i], response_lengths[i]) == 200) {
            completed += 1;
            latencies[latency_count] = completed_times[i];
            latency_count += 1;
        } else {
            failed += 1;
            if (sockets[i] != INVALID_SOCKET) {
                closesocket(sockets[i]);
            }
        }
    }
    double total_elapsed = now_ms() - started;
    double elapsed_seconds = total_elapsed / 1000.0;
    if (elapsed_seconds <= 0.0) {
        elapsed_seconds = 0.000001;
    }
    double median = 0.0;
    double p95 = 0.0;
    double min_latency = 0.0;
    double max_latency = 0.0;
    if (latency_count > 0) {
        qsort(latencies, (size_t)latency_count, sizeof(double), compare_double);
        min_latency = latencies[0];
        max_latency = latencies[latency_count - 1];
        if (latency_count % 2 == 1) {
            median = latencies[latency_count / 2];
        } else {
            median = (latencies[latency_count / 2 - 1] + latencies[latency_count / 2]) / 2.0;
        }
        int p95_index = ((latency_count * 95) + 99) / 100 - 1;
        if (p95_index < 0) {
            p95_index = 0;
        }
        if (p95_index >= latency_count) {
            p95_index = latency_count - 1;
        }
        p95 = latencies[p95_index];
    }
    printf(
        "MULTI clients=%d connected=%d completed=%d failed=%d elapsed_ms=%.3f throughput_rps=%.3f median_ms=%.3f p95_ms=%.3f min_ms=%.3f max_ms=%.3f\n",
        client_count,
        connected_count,
        completed,
        failed,
        total_elapsed,
        (double)completed / elapsed_seconds,
        median,
        p95,
        min_latency,
        max_latency
    );
    fflush(stdout);

    for (int i = 0; i < client_count; i++) {
        free(responses[i]);
    }
    free(responses);
    free(sockets);
    free(connecting);
    free(connected);
    free(done);
    free(response_lengths);
    free(completed_times);
    free(errors);
    free(latencies);
    if (failed != 0) {
        return 1;
    }
    return 0;
}

static int mode_partial(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: partial <port> <delay_ms>\n");
        return 2;
    }
    int port = 0;
    int delay_ms = 0;
    if (!parse_port(argv[1], &port) || !parse_positive_int(argv[2], &delay_ms)) {
        return 2;
    }
    int error = 0;
    double started = now_ms();
    SOCKET socket_handle = connect_loopback(port, 5000, 0, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    const char *part1 = "GET /fast HTTP/1.1\r\nHost: local";
    const char *part2 = "host\r\n\r\n";
    if (!send_all(socket_handle, part1, (int)strlen(part1), 5000, &error)) {
        closesocket(socket_handle);
        fprintf(stderr, "part1 send failed: %d\n", error);
        return 1;
    }
    printf("PARTIAL_SENT\n");
    fflush(stdout);
    sleep_ms(delay_ms);
    if (!send_all(socket_handle, part2, (int)strlen(part2), 5000, &error)) {
        closesocket(socket_handle);
        printf("PARTIAL status=0 elapsed_ms=%.3f error=%d\n", now_ms() - started, error);
        fflush(stdout);
        return 1;
    }
    char response[4096];
    int response_len = 0;
    int read_ok = recv_until_close(
        socket_handle,
        response,
        (int)sizeof(response),
        5000,
        &response_len,
        &error
    );
    closesocket(socket_handle);
    int status = read_ok ? response_status(response, response_len) : 0;
    printf(
        "PARTIAL status=%d response_len=%d elapsed_ms=%.3f error=%d\n",
        status,
        response_len,
        now_ms() - started,
        error
    );
    fflush(stdout);
    return status == 200 ? 0 : 1;
}

static int mode_disconnect_request(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: disconnect-request <port>\n");
        return 2;
    }
    int port = 0;
    if (!parse_port(argv[1], &port)) {
        return 2;
    }
    int error = 0;
    SOCKET socket_handle = connect_loopback(port, 5000, 0, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    const char *partial = "GET /fast HTTP/1.1\r\nHost: local";
    if (!send_all(socket_handle, partial, (int)strlen(partial), 5000, &error)) {
        closesocket(socket_handle);
        fprintf(stderr, "send failed: %d\n", error);
        return 1;
    }
    struct linger linger_option;
    linger_option.l_onoff = 1;
    linger_option.l_linger = 0;
    setsockopt(
        socket_handle,
        SOL_SOCKET,
        SO_LINGER,
        (const char *)&linger_option,
        (int)sizeof(linger_option)
    );
    closesocket(socket_handle);
    printf("DISCONNECT_REQUEST_SENT\n");
    fflush(stdout);
    return 0;
}

static int mode_disconnect_pending(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: disconnect-pending <port> <path> <delay_ms>\n");
        return 2;
    }
    int port = 0;
    int delay_ms = 0;
    if (!parse_port(argv[1], &port) || !parse_positive_int(argv[3], &delay_ms)) {
        return 2;
    }
    int error = 0;
    SOCKET socket_handle = connect_loopback(port, 5000, 0, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    char request[512];
    int request_len = snprintf(
        request,
        sizeof(request),
        "GET %s HTTP/1.1\r\nHost: localhost\r\n\r\n",
        argv[2]
    );
    if (!send_all(socket_handle, request, request_len, 5000, &error)) {
        closesocket(socket_handle);
        fprintf(stderr, "send failed: %d\n", error);
        return 1;
    }
    printf("DISCONNECT_PENDING_SENT\n");
    fflush(stdout);
    sleep_ms(delay_ms);
    struct linger linger_option;
    linger_option.l_onoff = 1;
    linger_option.l_linger = 0;
    setsockopt(
        socket_handle,
        SOL_SOCKET,
        SO_LINGER,
        (const char *)&linger_option,
        (int)sizeof(linger_option)
    );
    closesocket(socket_handle);
    printf("DISCONNECT_PENDING_CLOSED\n");
    fflush(stdout);
    return 0;
}

static int mode_disconnect_response(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: disconnect-response <port> [hold_ms]\n");
        return 2;
    }
    int port = 0;
    int hold_ms = 0;
    if (!parse_port(argv[1], &port)) {
        return 2;
    }
    if (argc > 2 && !parse_positive_int(argv[2], &hold_ms)) {
        return 2;
    }
    int error = 0;
    SOCKET socket_handle = connect_loopback(port, 5000, 512, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    const char *request = "GET /big HTTP/1.1\r\nHost: localhost\r\n\r\n";
    if (!send_all(socket_handle, request, (int)strlen(request), 5000, &error)) {
        closesocket(socket_handle);
        fprintf(stderr, "send failed: %d\n", error);
        return 1;
    }
    if (wait_socket(socket_handle, 0, 1000) <= 0) {
        closesocket(socket_handle);
        fprintf(stderr, "response not readable\n");
        return 1;
    }
    char buffer[64];
    int received = recv(socket_handle, buffer, (int)sizeof(buffer), 0);
    if (received < 0 && (WSAGetLastError() == WSAEWOULDBLOCK || WSAGetLastError() == WSAEINTR)) {
        received = 0;
    }
    if (hold_ms > 0) {
        sleep_ms(hold_ms);
    }
    struct linger linger_option;
    linger_option.l_onoff = 1;
    linger_option.l_linger = 0;
    setsockopt(
        socket_handle,
        SOL_SOCKET,
        SO_LINGER,
        (const char *)&linger_option,
        (int)sizeof(linger_option)
    );
    closesocket(socket_handle);
    printf("DISCONNECT_RESPONSE_CLOSED after_read=%d hold_ms=%d\n", received, hold_ms);
    fflush(stdout);
    return 0;
}

static int mode_hold(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: hold-until-close <port> [timeout_ms] [send_partial]\n");
        return 2;
    }
    int port = 0;
    int timeout_ms = 10000;
    int send_partial = 0;
    if (!parse_port(argv[1], &port)) {
        return 2;
    }
    if (argc > 2 && !parse_positive_int(argv[2], &timeout_ms)) {
        return 2;
    }
    if (argc > 3 && !parse_positive_int(argv[3], &send_partial)) {
        return 2;
    }
    int error = 0;
    double started = now_ms();
    SOCKET socket_handle = connect_loopback(port, 5000, 0, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    if (send_partial) {
        const char *partial = "GET /fast HTTP/1.1\r\nHost: local";
        if (!send_all(socket_handle, partial, (int)strlen(partial), 5000, &error)) {
            closesocket(socket_handle);
            fprintf(stderr, "send failed: %d\n", error);
            return 1;
        }
    }
    printf("HOLD_ACTIVE\n");
    fflush(stdout);
    char response[1024];
    int response_len = 0;
    int read_ok = recv_until_close(
        socket_handle,
        response,
        (int)sizeof(response),
        timeout_ms,
        &response_len,
        &error
    );
    closesocket(socket_handle);
    int raw_error = error;
    if (!read_ok && response_len == 0 && (error == 10054 || error == 10053)) {
        read_ok = 1;
        error = 0;
    }
    printf(
        "HOLD_CLOSED elapsed_ms=%.3f read_ok=%d response_len=%d error=%d raw_error=%d\n",
        now_ms() - started,
        read_ok,
        response_len,
        error,
        raw_error
    );
    fflush(stdout);
    if (!read_ok || response_len != 0) {
        return 1;
    }
    return 0;
}

static int mode_trickle(int argc, char **argv) {
    if (argc < 5) {
        fprintf(stderr, "usage: trickle <port> <bytes> <interval_ms> <timeout_ms>\n");
        return 2;
    }
    int port = 0;
    int total_bytes = 0;
    int interval_ms = 0;
    int timeout_ms = 0;
    if (!parse_port(argv[1], &port) ||
        !parse_positive_int(argv[2], &total_bytes) ||
        !parse_positive_int(argv[3], &interval_ms) ||
        !parse_positive_int(argv[4], &timeout_ms)) {
        return 2;
    }
    const char *request = "GET /fast HTTP/1.1\r\nHost: localhost\r\n\r\n";
    int request_size = (int)strlen(request);
    if (total_bytes > request_size) {
        total_bytes = request_size;
    }
    int error = 0;
    double started = now_ms();
    SOCKET socket_handle = connect_loopback(port, 5000, 0, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    int send_failed = 0;
    int closed = 0;
    int response_len = 0;
    double closed_ms = 0.0;
    for (int i = 0; i < total_bytes; i++) {
        if (wait_socket(socket_handle, 0, 0) > 0) {
            char buffer[512];
            int received = recv(socket_handle, buffer, (int)sizeof(buffer), 0);
            if (received == 0) {
                closed = 1;
                closed_ms = now_ms() - started;
                break;
            }
            if (received > 0) {
                response_len += received;
                closed_ms = now_ms() - started;
                break;
            }
        }
        if (!send_all(socket_handle, request + i, 1, 1000, &error)) {
            send_failed = 1;
            closed_ms = now_ms() - started;
            break;
        }
        sleep_ms(interval_ms);
    }
    int read_ok = 1;
    if (!closed) {
        char response[4096];
        int read_error = 0;
        read_ok = recv_until_close(
            socket_handle,
            response,
            (int)sizeof(response),
            timeout_ms,
            &response_len,
            &read_error
        );
        if (!read_ok) {
            error = read_error;
        }
        closed_ms = now_ms() - started;
    }
    closesocket(socket_handle);
    printf(
        "TRICKLE closed_ms=%.3f read_ok=%d response_len=%d send_failed=%d send_error=%d\n",
        closed_ms,
        read_ok,
        response_len,
        send_failed,
        error
    );
    fflush(stdout);
    if (!read_ok || response_len != 0) {
        return 1;
    }
    return 0;
}

static int mode_slow_reader(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: slow-reader <port> <hold_ms> [path] [timeout_ms]\n");
        return 2;
    }
    int port = 0;
    int hold_ms = 0;
    int timeout_ms = 10000;
    if (!parse_port(argv[1], &port) || !parse_positive_int(argv[2], &hold_ms)) {
        return 2;
    }
    const char *path = argc > 3 ? argv[3] : "/big";
    if (argc > 4 && (!parse_positive_int(argv[4], &timeout_ms) || timeout_ms < 100)) {
        return 2;
    }
    int error = 0;
    double started = now_ms();
    SOCKET socket_handle = connect_loopback(port, 5000, 512, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    char request[512];
    int request_len = snprintf(
        request,
        sizeof(request),
        "GET %s HTTP/1.1\r\nHost: localhost\r\n\r\n",
        path
    );
    if (!send_all(socket_handle, request, request_len, 5000, &error)) {
        closesocket(socket_handle);
        fprintf(stderr, "send failed: %d\n", error);
        return 1;
    }
    printf("SLOW_READER_SENT\n");
    fflush(stdout);
    sleep_ms(hold_ms);
    char response[32768];
    int response_len = 0;
    int read_ok = recv_until_close(
        socket_handle,
        response,
        (int)sizeof(response),
        timeout_ms,
        &response_len,
        &error
    );
    closesocket(socket_handle);
    int status = read_ok ? response_status(response, response_len) : 0;
    printf(
        "SLOW_READER status=%d response_len=%d elapsed_ms=%.3f error=%d read_ok=%d\n",
        status,
        response_len,
        now_ms() - started,
        error,
        read_ok
    );
    fflush(stdout);
    return (read_ok && response_len > 0) ? 0 : 1;
}

static int mode_slow_read(int argc, char **argv) {
    if (argc < 7) {
        fprintf(
            stderr,
            "usage: slow-read <port> <path> <rcvbuf> <chunk_bytes> <interval_ms> <timeout_ms> [hold_ms] [allow_partial]\n"
        );
        return 2;
    }
    int port = 0;
    int rcvbuf = 0;
    int chunk_bytes = 0;
    int interval_ms = 0;
    int timeout_ms = 0;
    int hold_ms = 0;
    int allow_partial = 0;
    if (!parse_port(argv[1], &port) ||
        !parse_positive_int(argv[3], &rcvbuf) ||
        rcvbuf < 1 || rcvbuf > 1048576 ||
        !parse_positive_int(argv[4], &chunk_bytes) ||
        chunk_bytes < 1 || chunk_bytes > 32768 ||
        !parse_positive_int(argv[5], &interval_ms) ||
        !parse_positive_int(argv[6], &timeout_ms) ||
        timeout_ms < 100) {
        return 2;
    }
    if (argc > 7 && !parse_positive_int(argv[7], &hold_ms)) {
        return 2;
    }
    if (argc > 8 && !parse_positive_int(argv[8], &allow_partial)) {
        return 2;
    }
    if (allow_partial > 1) {
        return 2;
    }

    int error = 0;
    double started = now_ms();
    SOCKET socket_handle = connect_loopback(port, 5000, rcvbuf, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    char request[512];
    int request_len = snprintf(
        request,
        sizeof(request),
        "GET %s HTTP/1.1\r\nHost: localhost\r\n\r\n",
        argv[2]
    );
    if (!send_all(socket_handle, request, request_len, 5000, &error)) {
        closesocket(socket_handle);
        fprintf(stderr, "send failed: %d\n", error);
        return 1;
    }
    if (wait_socket(socket_handle, 0, 5000) <= 0) {
        error = WSAGetLastError();
        closesocket(socket_handle);
        fprintf(stderr, "response not readable: %d\n", error);
        return 1;
    }
    printf("SLOW_READ_READY\n");
    fflush(stdout);

    if (hold_ms > 0) {
        sleep_ms(hold_ms);
    }

    char response[32768];
    int response_len = 0;
    int chunks = 0;
    int read_ok = 0;
    double deadline = now_ms() + (double)timeout_ms;
    for (;;) {
        int remaining = (int)(deadline - now_ms());
        if (remaining <= 0) {
            error = WSAETIMEDOUT;
            break;
        }
        int wait_result = wait_socket(socket_handle, 0, remaining);
        if (wait_result < 0) {
            error = WSAGetLastError();
            break;
        }
        if (wait_result == 0) {
            error = WSAETIMEDOUT;
            break;
        }
        int want = chunk_bytes;
        if (want > (int)sizeof(response) - response_len) {
            want = (int)sizeof(response) - response_len;
        }
        if (want <= 0) {
            read_ok = 1;
            break;
        }
        int received = recv(socket_handle, response + response_len, want, 0);
        if (received == SOCKET_ERROR) {
            int error_code = WSAGetLastError();
            if (error_code == WSAEWOULDBLOCK || error_code == WSAEINTR) {
                continue;
            }
            error = error_code;
            break;
        }
        if (received == 0) {
            read_ok = 1;
            break;
        }
        response_len += received;
        chunks += 1;
        if (interval_ms > 0) {
            sleep_ms(interval_ms);
        }
    }
    closesocket(socket_handle);

    int status = 0;
    int header_end = -1;
    int content_length = -1;
    int body_all_b = 0;
    int complete = response_is_complete(
        response,
        response_len,
        &status,
        &header_end,
        &content_length,
        &body_all_b
    );
    if (strcmp(argv[2], "/big") == 0 && !body_all_b) {
        complete = 0;
    }
    printf(
        "SLOW_READ status=%d response_len=%d chunks=%d complete=%d body_all_b=%d content_length=%d elapsed_ms=%.3f read_ok=%d error=%d held_ms=%d\n",
        status,
        response_len,
        chunks,
        complete,
        body_all_b,
        content_length,
        now_ms() - started,
        read_ok,
        error,
        hold_ms
    );
    fflush(stdout);
    if (complete && read_ok && error == 0) {
        return 0;
    }
    if (allow_partial && response_len > 0 && error != WSAETIMEDOUT) {
        return 0;
    }
    return 1;
}

static int mode_malformed(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: malformed <port> [count]\n");
        return 2;
    }
    int port = 0;
    int count = 1;
    if (!parse_port(argv[1], &port)) {
        return 2;
    }
    if (argc > 2 && !parse_positive_int(argv[2], &count)) {
        return 2;
    }
    if (count < 1 || count > 1000000) {
        return 2;
    }
    const char *payload = "GET /fast HTTP/1.1\r\nBrokenHeader\r\n\r\n";
    int completed = 0;
    int failed = 0;
    int last_status = 0;
    int last_response_len = 0;
    int last_error = 0;
    int last_read_ok = 0;
    for (int index = 0; index < count; index++) {
        int error = 0;
        last_error = 0;
        last_status = 0;
        last_response_len = 0;
        last_read_ok = 0;
        SOCKET socket_handle = connect_loopback(port, 5000, 0, &error);
        if (socket_handle == INVALID_SOCKET) {
            last_error = error;
            failed += 1;
            continue;
        }
        if (!send_all(socket_handle, payload, (int)strlen(payload), 5000, &error)) {
            closesocket(socket_handle);
            last_error = error;
            failed += 1;
            continue;
        }
        char response[4096];
        int response_len = 0;
        int read_ok = recv_until_close(
            socket_handle,
            response,
            (int)sizeof(response),
            5000,
            &response_len,
            &error
        );
        closesocket(socket_handle);
        int status = read_ok ? response_status(response, response_len) : 0;
        last_status = status;
        last_response_len = response_len;
        last_error = error;
        last_read_ok = read_ok;
        if (read_ok && status == 400) {
            completed += 1;
        } else {
            failed += 1;
        }
    }
    printf(
        "MALFORMED count=%d completed=%d failed=%d status=%d response_len=%d error=%d read_ok=%d\n",
        count,
        completed,
        failed,
        last_status,
        last_response_len,
        last_error,
        last_read_ok
    );
    fflush(stdout);
    return failed == 0 ? 0 : 1;
}

static int mode_oversized(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: oversized <port> <bytes>\n");
        return 2;
    }
    int port = 0;
    int total_bytes = 0;
    if (!parse_port(argv[1], &port) || !parse_positive_int(argv[2], &total_bytes) ||
        total_bytes < 16 || total_bytes > 1048576) {
        return 2;
    }
    int error = 0;
    SOCKET socket_handle = connect_loopback(port, 5000, 0, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    const char *prefix = "GET /fast HTTP/1.1\r\nHost: localhost\r\nX-Fill: ";
    char *payload = (char *)malloc((size_t)total_bytes);
    if (!payload) {
        closesocket(socket_handle);
        return 1;
    }
    int prefix_len = (int)strlen(prefix);
    if (prefix_len > total_bytes) {
        prefix_len = total_bytes;
    }
    memcpy(payload, prefix, (size_t)prefix_len);
    if (prefix_len < total_bytes) {
        memset(payload + prefix_len, 'A', (size_t)(total_bytes - prefix_len));
    }
    int send_ok = send_all(socket_handle, payload, total_bytes, 5000, &error);
    free(payload);
    char response[4096];
    int response_len = 0;
    int read_ok = recv_until_close(
        socket_handle,
        response,
        (int)sizeof(response),
        5000,
        &response_len,
        &error
    );
    closesocket(socket_handle);
    int status = read_ok ? response_status(response, response_len) : 0;
    printf(
        "OVERSIZED status=%d response_len=%d error=%d read_ok=%d send_ok=%d\n",
        status,
        response_len,
        error,
        read_ok,
        send_ok
    );
    fflush(stdout);
    return (read_ok && status == 413) ? 0 : 1;
}

static int mode_status(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: status <port> <path> <expected_status> [timeout_ms]\n");
        return 2;
    }
    int port = 0;
    int expected = 0;
    int timeout_ms = 5000;
    if (!parse_port(argv[1], &port) || !parse_positive_int(argv[3], &expected)) {
        return 2;
    }
    if (argc > 4 && !parse_positive_int(argv[4], &timeout_ms)) {
        return 2;
    }
    int error = 0;
    SOCKET socket_handle = connect_loopback(port, 5000, 0, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    char request[512];
    int request_len = snprintf(
        request,
        sizeof(request),
        "GET %s HTTP/1.1\r\nHost: localhost\r\n\r\n",
        argv[2]
    );
    if (!send_all(socket_handle, request, request_len, 5000, &error)) {
        closesocket(socket_handle);
        printf("STATUS path=%s status=0 expected=%d error=%d\n", argv[2], expected, error);
        fflush(stdout);
        return 1;
    }
    char response[4096];
    int response_len = 0;
    int read_ok = recv_until_close(
        socket_handle,
        response,
        (int)sizeof(response),
        timeout_ms,
        &response_len,
        &error
    );
    closesocket(socket_handle);
    int status = read_ok ? response_status(response, response_len) : 0;
    printf(
        "STATUS path=%s status=%d expected=%d response_len=%d error=%d read_ok=%d\n",
        argv[2],
        status,
        expected,
        response_len,
        error,
        read_ok
    );
    fflush(stdout);
    return (read_ok && status == expected) ? 0 : 1;
}

static int mode_expect_close(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: expect-close <port> <path> [timeout_ms]\n");
        return 2;
    }
    int port = 0;
    int timeout_ms = 5000;
    if (!parse_port(argv[1], &port)) {
        return 2;
    }
    if (argc > 3 && !parse_positive_int(argv[3], &timeout_ms)) {
        return 2;
    }
    int error = 0;
    SOCKET socket_handle = connect_loopback(port, 5000, 0, &error);
    if (socket_handle == INVALID_SOCKET) {
        fprintf(stderr, "connect failed: %d\n", error);
        return 1;
    }
    char request[512];
    int request_len = snprintf(
        request,
        sizeof(request),
        "GET %s HTTP/1.1\r\nHost: localhost\r\n\r\n",
        argv[2]
    );
    if (!send_all(socket_handle, request, request_len, 5000, &error)) {
        closesocket(socket_handle);
        printf("EXPECT_CLOSE path=%s send_failed=1 error=%d\n", argv[2], error);
        fflush(stdout);
        return 1;
    }
    char response[4096];
    int response_len = 0;
    int read_ok = recv_until_close(
        socket_handle,
        response,
        (int)sizeof(response),
        timeout_ms,
        &response_len,
        &error
    );
    closesocket(socket_handle);
    printf(
        "EXPECT_CLOSE path=%s read_ok=%d response_len=%d error=%d\n",
        argv[2],
        read_ok,
        response_len,
        error
    );
    fflush(stdout);
    return (read_ok && response_len == 0) ? 0 : 1;
}

static int mode_cycles(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: cycles <port> <count> [path] [timeout_ms] [expected_status]\n");
        return 2;
    }
    int port = 0;
    int count = 0;
    int timeout_ms = 5000;
    int expected_status = 200;
    if (!parse_port(argv[1], &port) || !parse_positive_int(argv[2], &count)) {
        return 2;
    }
    const char *path = argc > 3 ? argv[3] : "/fast";
    if (argc > 4 && !parse_positive_int(argv[4], &timeout_ms)) {
        return 2;
    }
    if (argc > 5 && !parse_positive_int(argv[5], &expected_status)) {
        return 2;
    }
    if (expected_status < 100 || expected_status > 599) {
        return 2;
    }
    char request[512];
    int request_len = snprintf(
        request,
        sizeof(request),
        "GET %s HTTP/1.1\r\nHost: localhost\r\n\r\n",
        path
    );
    int completed = 0;
    int failed = 0;
    int error = 0;
    double started = now_ms();
    for (int i = 0; i < count; i++) {
        SOCKET socket_handle = connect_loopback(port, timeout_ms, 0, &error);
        if (socket_handle == INVALID_SOCKET) {
            failed += 1;
            continue;
        }
        if (!send_all(socket_handle, request, request_len, timeout_ms, &error)) {
            closesocket(socket_handle);
            failed += 1;
            continue;
        }
        char response[4096];
        int response_len = 0;
        int read_ok = recv_until_close(
            socket_handle,
            response,
            (int)sizeof(response),
            timeout_ms,
            &response_len,
            &error
        );
        closesocket(socket_handle);
        if (read_ok && response_status(response, response_len) == expected_status) {
            completed += 1;
        } else {
            failed += 1;
        }
    }
    printf(
        "CYCLES count=%d completed=%d failed=%d expected_status=%d elapsed_ms=%.3f\n",
        count,
        completed,
        failed,
        expected_status,
        now_ms() - started
    );
    fflush(stdout);
    return failed == 0 ? 0 : 1;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: event_loop_client <mode> ...\n");
        return 2;
    }
    WSADATA data;
    int startup = WSAStartup(MAKEWORD(2, 2), &data);
    if (startup != 0) {
        fprintf(stderr, "WSAStartup failed: %d\n", startup);
        return 1;
    }
    client_target_address = htonl(INADDR_LOOPBACK);
    const char *address_override = getenv("EVENT_LOOP_CLIENT_ADDR");
    if (address_override != NULL && address_override[0] != '\0') {
        unsigned long parsed_address = inet_addr(address_override);
        if (parsed_address == INADDR_NONE) {
            fprintf(stderr, "invalid EVENT_LOOP_CLIENT_ADDR: %s\n", address_override);
            WSACleanup();
            return 2;
        }
        client_target_address = (uint32_t)parsed_address;
    }
    int result = 2;
    if (strcmp(argv[1], "request") == 0) {
        result = mode_request(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "multi") == 0) {
        result = mode_multi(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "partial") == 0) {
        result = mode_partial(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "disconnect-request") == 0) {
        result = mode_disconnect_request(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "disconnect-pending") == 0) {
        result = mode_disconnect_pending(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "disconnect-response") == 0) {
        result = mode_disconnect_response(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "hold-until-close") == 0) {
        result = mode_hold(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "trickle") == 0) {
        result = mode_trickle(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "slow-reader") == 0) {
        result = mode_slow_reader(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "slow-read") == 0) {
        result = mode_slow_read(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "malformed") == 0) {
        result = mode_malformed(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "oversized") == 0) {
        result = mode_oversized(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "status") == 0) {
        result = mode_status(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "expect-close") == 0) {
        result = mode_expect_close(argc - 1, argv + 1);
    } else if (strcmp(argv[1], "cycles") == 0) {
        result = mode_cycles(argc - 1, argv + 1);
    } else {
        fprintf(stderr, "unknown mode: %s\n", argv[1]);
        result = 2;
    }
    WSACleanup();
    return result;
}
