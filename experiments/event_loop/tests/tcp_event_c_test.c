#include "../tcp_event.c"

#include <stdio.h>
#include <string.h>

static feather_event_slice_u8 make_u8_slice(const void *data, int64_t len) {
    feather_event_slice_u8 slice;
    slice.data = (uint8_t *)data;
    slice.len = len;
    return slice;
}

static feather_event_slice_u8 make_u8_buffer(void *data, int64_t len) {
    feather_event_slice_u8 slice;
    slice.data = (uint8_t *)data;
    slice.len = len;
    return slice;
}

static feather_event_slice_u64 make_u64_slice(uint64_t *data, int64_t len) {
    feather_event_slice_u64 slice;
    slice.data = data;
    slice.len = len;
    return slice;
}

static int fail(const char *label, int64_t value) {
    fprintf(stderr, "%s: %lld\n", label, (long long)value);
    return 1;
}

static SOCKET raw_connect_loopback(int32_t port) {
    SOCKET client = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (client == INVALID_SOCKET) {
        return INVALID_SOCKET;
    }
    struct sockaddr_in target;
    memset(&target, 0, sizeof(target));
    target.sin_family = AF_INET;
    target.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    target.sin_port = htons((u_short)port);
    if (connect(client, (const struct sockaddr *)&target, (int)sizeof(target)) == SOCKET_ERROR) {
        closesocket(client);
        return INVALID_SOCKET;
    }
    return client;
}

static int test_repeated_init_cleanup(void) {
    int64_t error = 0;
    for (int i = 0; i < 5; i++) {
        if (!feather_event_init(&error) || error != FEATHER_EVENT_ERROR_NONE) {
            return fail("event init", error);
        }
        if (!feather_event_cleanup(&error) || error != FEATHER_EVENT_ERROR_NONE) {
            return fail("event cleanup", error);
        }
    }
    return 0;
}

static int test_validation(void) {
    int64_t error = 0;
    int64_t ready_count = 0;
    uint64_t listener = 0;
    int32_t port = 0;
    uint64_t handles[FEATHER_EVENT_MAX_HANDLES + 1];
    uint8_t interest[FEATHER_EVENT_MAX_HANDLES];
    uint8_t readiness[FEATHER_EVENT_MAX_HANDLES];
    memset(handles, 0, sizeof(handles));
    memset(interest, FEATHER_EVENT_READABLE, sizeof(interest));
    memset(readiness, 0, sizeof(readiness));

    if (feather_event_listen(-1, &listener, &port, &error) || error != FEATHER_EVENT_ERROR_INVALID_PORT) {
        return fail("invalid port -1", error);
    }
    if (feather_event_listen(65536, &listener, &port, &error) || error != FEATHER_EVENT_ERROR_INVALID_PORT) {
        return fail("invalid port 65536", error);
    }
    if (feather_event_close(0, &error) || error != FEATHER_EVENT_ERROR_INVALID_HANDLE) {
        return fail("close invalid handle", error);
    }
    if (feather_event_accept(0, &listener, &error) != -1 || error != FEATHER_EVENT_ERROR_INVALID_HANDLE) {
        return fail("accept invalid handle", error);
    }

    uint8_t byte = 0;
    if (feather_event_recv(0, make_u8_slice(&byte, 1), &error) != -1 ||
        error != FEATHER_EVENT_ERROR_INVALID_HANDLE) {
        return fail("recv invalid handle", error);
    }
    if (feather_event_send(0, make_u8_slice(&byte, 1), &error) != -1 ||
        error != FEATHER_EVENT_ERROR_INVALID_HANDLE) {
        return fail("send invalid handle", error);
    }

    if (feather_event_poll(
        make_u64_slice(handles, FEATHER_EVENT_MAX_HANDLES + 1),
        make_u8_slice(interest, FEATHER_EVENT_MAX_HANDLES),
        make_u8_slice(readiness, FEATHER_EVENT_MAX_HANDLES),
        0,
        &ready_count,
        &error
    ) || error != FEATHER_EVENT_ERROR_TOO_MANY_HANDLES) {
        return fail("poll too many handles", error);
    }
    if (feather_event_poll(
        make_u64_slice(handles, 0),
        make_u8_slice(interest, 0),
        make_u8_slice(readiness, 0),
        -1,
        &ready_count,
        &error
    ) || error != FEATHER_EVENT_ERROR_INVALID_TIMEOUT) {
        return fail("poll negative timeout", error);
    }
    if (feather_event_poll(
        make_u64_slice(handles, 0),
        make_u8_slice(interest, 0),
        make_u8_slice(readiness, 0),
        86400001,
        &ready_count,
        &error
    ) || error != FEATHER_EVENT_ERROR_INVALID_TIMEOUT) {
        return fail("poll large timeout", error);
    }
    if (!feather_event_init(&error) || !feather_event_listen(0, &listener, &port, &error) ||
        port <= 0) {
        return fail("validation listen", error);
    }
    if (!feather_event_poll(
        make_u64_slice(handles, 0),
        make_u8_slice(interest, 0),
        make_u8_slice(readiness, 0),
        0,
        &ready_count,
        &error
    ) || error != FEATHER_EVENT_ERROR_NONE || ready_count != 0) {
        return fail("poll empty set", error);
    }
    handles[0] = listener;
    interest[0] = 8;
    if (feather_event_poll(
        make_u64_slice(handles, 1),
        make_u8_slice(interest, 1),
        make_u8_slice(readiness, 1),
        0,
        &ready_count,
        &error
    ) || error != FEATHER_EVENT_ERROR_INVALID_ARGUMENT) {
        return fail("poll invalid interest", error);
    }
    interest[0] = FEATHER_EVENT_READABLE;
    handles[0] = 0;
    if (feather_event_poll(
        make_u64_slice(handles, 1),
        make_u8_slice(interest, 1),
        make_u8_slice(readiness, 1),
        0,
        &ready_count,
        &error
    ) || error != FEATHER_EVENT_ERROR_INVALID_HANDLE) {
        return fail("poll zero handle", error);
    }
    if (feather_event_set_send_buffer(0, 512, &error) || error != FEATHER_EVENT_ERROR_INVALID_HANDLE) {
        return fail("send buffer invalid handle", error);
    }
    if (feather_event_set_send_buffer(listener, 0, &error) ||
        error != FEATHER_EVENT_ERROR_INVALID_ARGUMENT) {
        return fail("send buffer zero", error);
    }
    if (feather_event_set_send_buffer(listener, FEATHER_EVENT_MAX_SEND_BUFFER_BYTES + 1, &error) ||
        error != FEATHER_EVENT_ERROR_INVALID_ARGUMENT) {
        return fail("send buffer too large", error);
    }
    if (!feather_event_set_send_buffer(listener, 512, &error) || error != FEATHER_EVENT_ERROR_NONE) {
        return fail("send buffer valid", error);
    }
    if (!feather_event_close(listener, &error)) {
        return fail("validation close listener", error);
    }
    if (!feather_event_cleanup(&error)) {
        return fail("validation cleanup", error);
    }
    return 0;
}

static int test_listen_ipv4(void) {
    int64_t error = 0;
    uint64_t listener = 0;
    int32_t port = 0;
    if (!feather_event_init(&error)) {
        return fail("ipv4 init", error);
    }
    if (feather_event_listen_ipv4((uint32_t)INADDR_LOOPBACK, -1, &listener, &port, &error) ||
        error != FEATHER_EVENT_ERROR_INVALID_PORT) {
        feather_event_cleanup(&error);
        return fail("ipv4 invalid port", error);
    }
    if (!feather_event_listen_ipv4((uint32_t)INADDR_LOOPBACK, 0, &listener, &port, &error) ||
        error != FEATHER_EVENT_ERROR_NONE || port <= 0) {
        feather_event_cleanup(&error);
        return fail("ipv4 listen", error);
    }
    if (!feather_event_close(listener, &error) || !feather_event_cleanup(&error)) {
        return fail("ipv4 cleanup", error);
    }
    return 0;
}

static int test_poll_timeout_and_listen(void) {
    int64_t error = 0;
    int64_t ready_count = 0;
    uint64_t listener = 0;
    int32_t port = 0;
    uint64_t handles[1];
    uint8_t interest[1] = { FEATHER_EVENT_READABLE };
    uint8_t readiness[1] = { 0 };

    if (!feather_event_init(&error)) {
        return fail("listen test init", error);
    }
    if (!feather_event_listen(0, &listener, &port, &error) || port <= 0) {
        return fail("listen test listen", error);
    }
    handles[0] = listener;
    int64_t started = feather_event_now_ms();
    if (!feather_event_poll(
        make_u64_slice(handles, 1),
        make_u8_slice(interest, 1),
        make_u8_slice(readiness, 1),
        60,
        &ready_count,
        &error
    )) {
        return fail("poll timeout", error);
    }
    int64_t elapsed = feather_event_now_ms() - started;
    if (ready_count != 0 || readiness[0] != 0 || elapsed < 40 || elapsed > 1500) {
        fprintf(stderr, "poll timeout wrong: ready=%lld mask=%u elapsed=%lld\n",
            (long long)ready_count, (unsigned)readiness[0], (long long)elapsed);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return 1;
    }

    uint64_t accepted = 0;
    if (feather_event_accept(listener, &accepted, &error) != 0 || accepted != 0) {
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("accept without client", error);
    }

    SOCKET client = raw_connect_loopback(port);
    if (client == INVALID_SOCKET) {
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("raw connect", (int64_t)WSAGetLastError());
    }

    if (!feather_event_poll(
        make_u64_slice(handles, 1),
        make_u8_slice(interest, 1),
        make_u8_slice(readiness, 1),
        1000,
        &ready_count,
        &error
    ) || ready_count != 1 || (readiness[0] & FEATHER_EVENT_READABLE) == 0) {
        closesocket(client);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("poll listener ready", error);
    }

    if (feather_event_accept(listener, &accepted, &error) != 1 || accepted == 0) {
        closesocket(client);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("accept client", error);
    }
    uint64_t extra = 0;
    if (feather_event_accept(listener, &extra, &error) != 0 || extra != 0) {
        closesocket(client);
        feather_event_close(accepted, &error);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("accept drained", error);
    }

    const char payload[] = "ping";
    if (send(client, payload, 4, 0) != 4) {
        closesocket(client);
        feather_event_close(accepted, &error);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("raw send", (int64_t)WSAGetLastError());
    }

    uint64_t connection_handles[1] = { accepted };
    uint8_t connection_interest[1] = { FEATHER_EVENT_READABLE };
    uint8_t connection_readiness[1] = { 0 };
    if (!feather_event_poll(
        make_u64_slice(connection_handles, 1),
        make_u8_slice(connection_interest, 1),
        make_u8_slice(connection_readiness, 1),
        1000,
        &ready_count,
        &error
    ) || ready_count != 1 || (connection_readiness[0] & FEATHER_EVENT_READABLE) == 0) {
        closesocket(client);
        feather_event_close(accepted, &error);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("poll connection readable", error);
    }

    uint8_t buffer[16];
    int64_t received = feather_event_recv(accepted, make_u8_buffer(buffer, 16), &error);
    if (received != 4 || memcmp(buffer, payload, 4) != 0 || error != 0) {
        fprintf(stderr, "recv mismatch n=%lld error=%lld\n", (long long)received, (long long)error);
        closesocket(client);
        feather_event_close(accepted, &error);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return 1;
    }
    received = feather_event_recv(accepted, make_u8_buffer(buffer, 16), &error);
    if (received != -1 || error != WSAEWOULDBLOCK) {
        fprintf(stderr, "recv wouldblock mismatch n=%lld error=%lld\n", (long long)received, (long long)error);
        closesocket(client);
        feather_event_close(accepted, &error);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return 1;
    }

    closesocket(client);
    if (!feather_event_poll(
        make_u64_slice(connection_handles, 1),
        make_u8_slice(connection_interest, 1),
        make_u8_slice(connection_readiness, 1),
        1000,
        &ready_count,
        &error
    ) || ready_count != 1 || (connection_readiness[0] & FEATHER_EVENT_READABLE) == 0) {
        feather_event_close(accepted, &error);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("poll connection eof", error);
    }
    received = feather_event_recv(accepted, make_u8_buffer(buffer, 16), &error);
    if (received != 0 || error != 0) {
        fprintf(stderr, "recv eof mismatch n=%lld error=%lld\n", (long long)received, (long long)error);
        feather_event_close(accepted, &error);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return 1;
    }

    if (!feather_event_close(accepted, &error) || !feather_event_close(listener, &error) ||
        !feather_event_cleanup(&error)) {
        return fail("poll listener cleanup", error);
    }
    return 0;
}

static int test_multiple_accepts(void) {
    int64_t error = 0;
    int64_t ready_count = 0;
    uint64_t listener = 0;
    int32_t port = 0;
    const int client_count = 4;
    SOCKET clients[4];
    uint64_t accepted[4];

    if (!feather_event_init(&error)) {
        return fail("multi init", error);
    }
    if (!feather_event_listen(0, &listener, &port, &error)) {
        return fail("multi listen", error);
    }
    for (int i = 0; i < client_count; i++) {
        clients[i] = raw_connect_loopback(port);
        if (clients[i] == INVALID_SOCKET) {
            uint64_t handles[1] = { listener };
            uint8_t interest[1] = { FEATHER_EVENT_READABLE };
            uint8_t readiness[1] = { 0 };
            feather_event_poll(
                make_u64_slice(handles, 1),
                make_u8_slice(interest, 1),
                make_u8_slice(readiness, 1),
                10,
                &ready_count,
                &error
            );
            while (feather_event_accept(listener, &accepted[0], &error) == 1) {
                feather_event_close(accepted[0], &error);
            }
            for (int j = 0; j < i; j++) {
                closesocket(clients[j]);
            }
            feather_event_close(listener, &error);
            feather_event_cleanup(&error);
            return fail("multi connect", (int64_t)WSAGetLastError());
        }
    }

    uint64_t handles[1] = { listener };
    uint8_t interest[1] = { FEATHER_EVENT_READABLE };
    uint8_t readiness[1] = { 0 };
    if (!feather_event_poll(
        make_u64_slice(handles, 1),
        make_u8_slice(interest, 1),
        make_u8_slice(readiness, 1),
        1000,
        &ready_count,
        &error
    ) || ready_count != 1) {
        for (int i = 0; i < client_count; i++) {
            closesocket(clients[i]);
        }
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("multi poll listener", error);
    }

    int accepted_count = 0;
    for (;;) {
        uint64_t connection = 0;
        int64_t outcome = feather_event_accept(listener, &connection, &error);
        if (outcome == 0) {
            break;
        }
        if (outcome < 0 || accepted_count >= client_count) {
            if (connection != 0) {
                feather_event_close(connection, &error);
            }
            for (int i = 0; i < client_count; i++) {
                closesocket(clients[i]);
            }
            feather_event_close(listener, &error);
            feather_event_cleanup(&error);
            return fail("multi accept", error);
        }
        accepted[accepted_count] = connection;
        accepted_count += 1;
    }
    if (accepted_count != client_count) {
        fprintf(stderr, "multi accept count=%d expected=%d\n", accepted_count, client_count);
        for (int i = 0; i < client_count; i++) {
            closesocket(clients[i]);
        }
        for (int i = 0; i < accepted_count; i++) {
            feather_event_close(accepted[i], &error);
        }
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return 1;
    }

    for (int i = 0; i < accepted_count; i++) {
        feather_event_close(accepted[i], &error);
    }
    for (int i = 0; i < client_count; i++) {
        closesocket(clients[i]);
    }
    if (!feather_event_close(listener, &error) || !feather_event_cleanup(&error)) {
        return fail("multi cleanup", error);
    }
    return 0;
}

static int test_partial_send_and_writable(void) {
    int64_t error = 0;
    int64_t ready_count = 0;
    uint64_t listener = 0;
    uint64_t server = 0;
    int32_t port = 0;
    const int64_t total = 512 * 1024;
    static uint8_t payload[512 * 1024];
    memset(payload, 'A', sizeof(payload));

    if (!feather_event_init(&error)) {
        return fail("partial send init", error);
    }
    if (!feather_event_listen(0, &listener, &port, &error)) {
        return fail("partial send listen", error);
    }

    SOCKET client = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (client == INVALID_SOCKET) {
        return fail("partial send client socket", (int64_t)WSAGetLastError());
    }
    int small_receive = 512;
    setsockopt(client, SOL_SOCKET, SO_RCVBUF, (const char *)&small_receive, (int)sizeof(small_receive));
    DWORD receive_timeout = 2000;
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, (const char *)&receive_timeout, (int)sizeof(receive_timeout));

    struct sockaddr_in target;
    memset(&target, 0, sizeof(target));
    target.sin_family = AF_INET;
    target.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    target.sin_port = htons((u_short)port);
    if (connect(client, (const struct sockaddr *)&target, (int)sizeof(target)) == SOCKET_ERROR) {
        closesocket(client);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("partial send connect", (int64_t)WSAGetLastError());
    }

    uint64_t handles[1] = { listener };
    uint8_t interest[1] = { FEATHER_EVENT_READABLE };
    uint8_t readiness[1] = { 0 };
    if (!feather_event_poll(
        make_u64_slice(handles, 1),
        make_u8_slice(interest, 1),
        make_u8_slice(readiness, 1),
        1000,
        &ready_count,
        &error
    )) {
        closesocket(client);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("partial send poll listener", error);
    }
    if (feather_event_accept(listener, &server, &error) != 1) {
        closesocket(client);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("partial send accept", error);
    }
    if (!feather_event_set_send_buffer(server, 1024, &error)) {
        closesocket(client);
        feather_event_close(server, &error);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return fail("partial send buffer config", error);
    }

    int64_t sent = 0;
    int blocked = 0;
    while (sent < total) {
        int64_t chunk = total - sent;
        if (chunk > 4096) {
            chunk = 4096;
        }
        int64_t outcome = feather_event_send(server, make_u8_slice(payload + sent, chunk), &error);
        if (outcome < 0) {
            if (error != WSAEWOULDBLOCK) {
                closesocket(client);
                feather_event_close(server, &error);
                feather_event_close(listener, &error);
                feather_event_cleanup(&error);
                return fail("partial send error", error);
            }
            blocked = 1;
            break;
        }
        if (outcome == 0) {
            closesocket(client);
            feather_event_close(server, &error);
            feather_event_close(listener, &error);
            feather_event_cleanup(&error);
            return fail("partial send zero", outcome);
        }
        sent += outcome;
    }
    if (!blocked || sent <= 0 || sent >= total) {
        fprintf(stderr, "partial send did not block: sent=%lld blocked=%d\n", (long long)sent, blocked);
        closesocket(client);
        feather_event_close(server, &error);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return 1;
    }

    uint64_t connection_handles[1] = { server };
    uint8_t connection_interest[1] = { FEATHER_EVENT_WRITABLE };
    uint8_t connection_readiness[1] = { 0 };
    uint8_t receive_buffer[4096];
    int64_t received = 0;
    int guard = 0;
    while ((sent < total || received < sent) && guard < 20000) {
        guard += 1;
        if (received < sent) {
            int64_t want = sent - received;
            if (want > (int64_t)sizeof(receive_buffer)) {
                want = (int64_t)sizeof(receive_buffer);
            }
            int got = recv(client, (char *)receive_buffer, (int)want, 0);
            if (got <= 0) {
                closesocket(client);
                feather_event_close(server, &error);
                feather_event_close(listener, &error);
                feather_event_cleanup(&error);
                return fail("partial send client recv", (int64_t)WSAGetLastError());
            }
            for (int k = 0; k < got; k++) {
                if (receive_buffer[k] != 'A') {
                    closesocket(client);
                    feather_event_close(server, &error);
                    feather_event_close(listener, &error);
                    feather_event_cleanup(&error);
                    return fail("partial send corrupt byte", receive_buffer[k]);
                }
            }
            received += got;
        }
        if (sent < total) {
            if (!feather_event_poll(
                make_u64_slice(connection_handles, 1),
                make_u8_slice(connection_interest, 1),
                make_u8_slice(connection_readiness, 1),
                1000,
                &ready_count,
                &error
            )) {
                closesocket(client);
                feather_event_close(server, &error);
                feather_event_close(listener, &error);
                feather_event_cleanup(&error);
                return fail("partial send poll writable", error);
            }
            if (ready_count != 0 && (connection_readiness[0] & FEATHER_EVENT_WRITABLE) != 0) {
                int64_t chunk = total - sent;
                if (chunk > 4096) {
                    chunk = 4096;
                }
                int64_t outcome = feather_event_send(server, make_u8_slice(payload + sent, chunk), &error);
                if (outcome > 0) {
                    sent += outcome;
                } else if (!(outcome < 0 && error == WSAEWOULDBLOCK)) {
                    closesocket(client);
                    feather_event_close(server, &error);
                    feather_event_close(listener, &error);
                    feather_event_cleanup(&error);
                    return fail("partial send resume error", error);
                }
            }
        }
    }
    if (guard >= 20000 || sent != total || received != total) {
        fprintf(stderr, "partial send incomplete: sent=%lld received=%lld guard=%d\n",
            (long long)sent, (long long)received, guard);
        closesocket(client);
        feather_event_close(server, &error);
        feather_event_close(listener, &error);
        feather_event_cleanup(&error);
        return 1;
    }

    closesocket(client);
    if (!feather_event_close(server, &error) || !feather_event_close(listener, &error) ||
        !feather_event_cleanup(&error)) {
        return fail("partial send cleanup", error);
    }
    return 0;
}

static int test_repeated_listen_close(void) {
    int64_t error = 0;
    uint64_t listener = 0;
    int32_t port = 0;
    if (!feather_event_init(&error)) {
        return fail("cycle init", error);
    }
    for (int i = 0; i < 8; i++) {
        if (!feather_event_listen(0, &listener, &port, &error) || port <= 0) {
            return fail("cycle listen", error);
        }
        if (!feather_event_close(listener, &error)) {
            return fail("cycle close listener", error);
        }
    }
    if (!feather_event_cleanup(&error)) {
        return fail("cycle cleanup", error);
    }
    return 0;
}

int main(void) {
    int failed = 0;
    failed += test_repeated_init_cleanup();
    failed += test_validation();
    failed += test_listen_ipv4();
    failed += test_poll_timeout_and_listen();
    failed += test_multiple_accepts();
    failed += test_partial_send_and_writable();
    failed += test_repeated_listen_close();
    if (failed != 0) {
        return 1;
    }
    printf("All event transport C tests passed\n");
    return 0;
}
