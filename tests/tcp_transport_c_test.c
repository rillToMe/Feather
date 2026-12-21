#include "../src/tcp_transport.c"

#include <stdio.h>
#include <string.h>

static char captured[16];
static int64_t captured_len = 0;
static int call_count = 0;

static int WSAAPI fake_partial_send(SOCKET socket_handle, const char *buffer, int len, int flags) {
    (void)socket_handle;
    (void)flags;
    call_count += 1;
    if (call_count == 1) {
        WSASetLastError(WSAEINTR);
        return SOCKET_ERROR;
    }
    int take = len > 2 ? 2 : len;
    if (captured_len + take > (int64_t)sizeof(captured)) {
        return SOCKET_ERROR;
    }
    memcpy(captured + captured_len, buffer, (size_t)take);
    captured_len += take;
    return take;
}

static int WSAAPI fake_failed_send(SOCKET socket_handle, const char *buffer, int len, int flags) {
    (void)socket_handle;
    (void)buffer;
    (void)len;
    (void)flags;
    WSASetLastError(WSAECONNRESET);
    return SOCKET_ERROR;
}

static int test_partial_send(void) {
    const uint8_t payload[] = { 'h', 'e', 'l', 'l', 'o' };
    int64_t error = 0;
    call_count = 0;
    captured_len = 0;
    memset(captured, 0, sizeof(captured));

    uint8_t result = feather_tcp_send_loop(
        (SOCKET)0,
        payload,
        (int64_t)sizeof(payload),
        &error,
        fake_partial_send
    );
    if (!result || error != 0) {
        fprintf(stderr, "partial send failed: result=%u error=%lld\n", result, (long long)error);
        return 1;
    }
    if (captured_len != (int64_t)sizeof(payload) || memcmp(captured, payload, sizeof(payload)) != 0) {
        fprintf(stderr, "partial send captured wrong bytes\n");
        return 1;
    }
    if (call_count != 4) {
        fprintf(stderr, "partial send made %d calls, expected 4\n", call_count);
        return 1;
    }
    return 0;
}

static int test_failed_send(void) {
    const uint8_t payload[] = { 'x' };
    int64_t error = 0;
    uint8_t result = feather_tcp_send_loop(
        (SOCKET)0,
        payload,
        1,
        &error,
        fake_failed_send
    );
    if (result || error != WSAECONNRESET) {
        fprintf(stderr, "failed send not reported: result=%u error=%lld\n", result, (long long)error);
        return 1;
    }
    return 0;
}

static int failed_send_result(const char *label, int64_t error) {
    fprintf(stderr, "%s: error=%lld\n", label, (long long)error);
    return 1;
}

static feather_tcp_slice_u8 make_slice(const void *data, int64_t len) {
    feather_tcp_slice_u8 slice;
    slice.data = (uint8_t *)data;
    slice.len = len;
    return slice;
}

static void fill_loopback(struct sockaddr_in *address, int32_t port) {
    memset(address, 0, sizeof(*address));
    address->sin_family = AF_INET;
    address->sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address->sin_port = htons((u_short)port);
}

static int test_repeated_init_cleanup(void) {
    int64_t error = 0;
    for (int i = 0; i < 5; i++) {
        if (!feather_tcp_init(&error) || error != FEATHER_TCP_ERROR_NONE) {
            return failed_send_result("repeated init", error);
        }
        if (!feather_tcp_cleanup(&error) || error != FEATHER_TCP_ERROR_NONE) {
            return failed_send_result("repeated cleanup", error);
        }
    }
    return 0;
}

static int test_shutdown_send(void) {
    int64_t error = 0;
    uint64_t listener = 0;
    uint64_t client = 0;
    uint64_t server = 0;
    int32_t port = 0;
    int failed = 0;

    if (feather_tcp_shutdown_send(0, &error) || error != FEATHER_TCP_ERROR_INVALID_HANDLE) {
        return failed_send_result("invalid shutdown handle", error);
    }
    if (!feather_tcp_listen(0, &listener, &port, &error)) {
        return failed_send_result("shutdown listen", error);
    }
    if (!feather_tcp_connect(port, &client, &error)) {
        failed = failed_send_result("shutdown connect", error);
    }
    if (!failed && !feather_tcp_accept(listener, &server, &error)) {
        failed = failed_send_result("shutdown accept", error);
    }
    if (!failed) {
        if (!feather_tcp_shutdown_send(server, &error)) {
            failed = failed_send_result("shutdown send", error);
        } else {
            uint8_t buffer[8];
            int64_t received = feather_tcp_recv(client, make_slice(buffer, (int64_t)sizeof(buffer)), &error);
            if (received != 0 || error != FEATHER_TCP_ERROR_NONE) {
                fprintf(stderr, "shutdown recv got n=%lld error=%lld\n", (long long)received, (long long)error);
                failed = 1;
            }
        }
    }

    if (server != 0) {
        feather_tcp_close(server, &error);
    }
    if (client != 0) {
        feather_tcp_close(client, &error);
    }
    if (listener != 0) {
        feather_tcp_close(listener, &error);
    }
    return failed;
}

static int test_set_timeouts_validation(void) {
    int64_t error = 0;
    if (feather_tcp_set_timeouts(0, 100, 100, &error) || error != FEATHER_TCP_ERROR_INVALID_HANDLE) {
        return failed_send_result("invalid handle timeout", error);
    }
    if (feather_tcp_set_timeouts(1, -1, 100, &error) || error != FEATHER_TCP_ERROR_INVALID_TIMEOUT) {
        return failed_send_result("negative recv timeout", error);
    }
    if (feather_tcp_set_timeouts(1, 100, -1, &error) || error != FEATHER_TCP_ERROR_INVALID_TIMEOUT) {
        return failed_send_result("negative send timeout", error);
    }
    return 0;
}

static int test_receive_timeout(void) {
    int64_t error = 0;
    uint64_t listener = 0;
    uint64_t client = 0;
    uint64_t server = 0;
    int32_t port = 0;
    int failed = 0;

    if (!feather_tcp_listen(0, &listener, &port, &error)) {
        return failed_send_result("receive timeout listen", error);
    }
    if (!feather_tcp_connect(port, &client, &error)) {
        failed = failed_send_result("receive timeout connect", error);
    }
    if (!failed && !feather_tcp_accept(listener, &server, &error)) {
        failed = failed_send_result("receive timeout accept", error);
    }
    if (!failed && !feather_tcp_set_timeouts(server, 100, 500, &error)) {
        failed = failed_send_result("receive timeout configure", error);
    }
    if (!failed) {
        uint8_t buffer[8];
        int64_t received = feather_tcp_recv(server, make_slice(buffer, (int64_t)sizeof(buffer)), &error);
        if (received != -1 || error != WSAETIMEDOUT) {
            fprintf(stderr, "receive timeout got n=%lld error=%lld\n", (long long)received, (long long)error);
            failed = 1;
        }
    }

    if (server != 0) {
        feather_tcp_close(server, &error);
    }
    if (client != 0) {
        feather_tcp_close(client, &error);
    }
    if (listener != 0) {
        feather_tcp_close(listener, &error);
    }
    return failed;
}

static int test_send_timeout(void) {
    int64_t error = 0;
    int failed = 0;
    SOCKET listener = INVALID_SOCKET;
    SOCKET client = INVALID_SOCKET;
    SOCKET server = INVALID_SOCKET;

    listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (listener == INVALID_SOCKET) {
        return failed_send_result("send timeout listener socket", (int64_t)WSAGetLastError());
    }

    int small_buffer = 1024;
    setsockopt(listener, SOL_SOCKET, SO_RCVBUF, (const char *)&small_buffer, (int)sizeof(small_buffer));

    struct sockaddr_in address;
    fill_loopback(&address, 0);
    if (bind(listener, (const struct sockaddr *)&address, (int)sizeof(address)) == SOCKET_ERROR ||
        listen(listener, SOMAXCONN) == SOCKET_ERROR) {
        error = (int64_t)WSAGetLastError();
        failed = failed_send_result("send timeout listen", error);
        closesocket(listener);
        return failed;
    }

    int address_length = (int)sizeof(address);
    memset(&address, 0, sizeof(address));
    if (getsockname(listener, (struct sockaddr *)&address, &address_length) == SOCKET_ERROR) {
        error = (int64_t)WSAGetLastError();
        failed = failed_send_result("send timeout getsockname", error);
        closesocket(listener);
        return failed;
    }
    int32_t port = (int32_t)ntohs(address.sin_port);

    client = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (client == INVALID_SOCKET) {
        error = (int64_t)WSAGetLastError();
        failed = failed_send_result("send timeout client socket", error);
        closesocket(listener);
        return failed;
    }
    setsockopt(client, SOL_SOCKET, SO_SNDBUF, (const char *)&small_buffer, (int)sizeof(small_buffer));

    struct sockaddr_in target;
    fill_loopback(&target, port);
    if (connect(client, (const struct sockaddr *)&target, (int)sizeof(target)) == SOCKET_ERROR) {
        error = (int64_t)WSAGetLastError();
        failed = failed_send_result("send timeout connect", error);
        closesocket(client);
        closesocket(listener);
        return failed;
    }

    server = accept(listener, NULL, NULL);
    if (server == INVALID_SOCKET) {
        error = (int64_t)WSAGetLastError();
        failed = failed_send_result("send timeout accept", error);
        closesocket(client);
        closesocket(listener);
        return failed;
    }

    uint64_t client_handle = feather_tcp_encode_socket(client);
    if (!feather_tcp_set_timeouts(client_handle, 1000, 200, &error)) {
        failed = failed_send_result("send timeout configure", error);
    }

    if (!failed) {
        static uint8_t payload[64 * 1024];
        memset(payload, 'A', sizeof(payload));
        feather_tcp_slice_u8 slice = make_slice(payload, (int64_t)sizeof(payload));
        uint8_t result = 1;
        for (int attempt = 0; attempt < 1024; attempt++) {
            result = feather_tcp_send(client_handle, slice, &error);
            if (!result) {
                break;
            }
        }
        if (result || error != WSAETIMEDOUT) {
            fprintf(stderr, "send timeout got result=%u error=%lld\n", result, (long long)error);
            failed = 1;
        }
    }

    feather_tcp_close(client_handle, &error);
    closesocket(server);
    closesocket(listener);
    return failed;
}

static int test_client_disconnect_during_response(void) {
    int64_t error = 0;
    uint64_t listener = 0;
    uint64_t client = 0;
    uint64_t server = 0;
    int32_t port = 0;
    int failed = 0;

    if (!feather_tcp_listen(0, &listener, &port, &error)) {
        return failed_send_result("disconnect listen", error);
    }
    if (!feather_tcp_connect(port, &client, &error)) {
        failed = failed_send_result("disconnect connect", error);
    }
    if (!failed && !feather_tcp_accept(listener, &server, &error)) {
        failed = failed_send_result("disconnect accept", error);
    }
    if (!failed) {
        SOCKET raw_client = feather_tcp_decode_handle(client);
        struct linger linger_option;
        linger_option.l_onoff = 1;
        linger_option.l_linger = 0;
        if (setsockopt(
            raw_client,
            SOL_SOCKET,
            SO_LINGER,
            (const char *)&linger_option,
            (int)sizeof(linger_option)
        ) == SOCKET_ERROR) {
            failed = failed_send_result("disconnect linger", (int64_t)WSAGetLastError());
        } else {
            feather_tcp_close(client, &error);
            client = 0;
            Sleep(50);
            const uint8_t payload[] = { 'h', 'e', 'l', 'l', 'o' };
            uint8_t result = feather_tcp_send(
                server,
                make_slice(payload, (int64_t)sizeof(payload)),
                &error
            );
            if (result || error == 0) {
                fprintf(stderr, "disconnect send got result=%u error=%lld\n", result, (long long)error);
                failed = 1;
            }
        }
    }

    if (server != 0) {
        feather_tcp_close(server, &error);
    }
    if (client != 0) {
        feather_tcp_close(client, &error);
    }
    if (listener != 0) {
        feather_tcp_close(listener, &error);
    }
    return failed;
}

static int test_listen_ipv4(void) {
    int64_t error = 0;
    uint64_t listener = 0;
    uint64_t client = 0;
    uint64_t server = 0;
    int32_t port = 0;
    int32_t bound_port = 0;
    int failed = 0;

    if (feather_tcp_listen_ipv4(0x7F000001u, -1, &listener, &bound_port, &error)) {
        fprintf(stderr, "ipv4 listen accepted invalid port\n");
        failed = 1;
    } else if (error != FEATHER_TCP_ERROR_INVALID_PORT || listener != 0 || bound_port != 0) {
        return failed_send_result("ipv4 invalid port listen", error);
    }

    if (!feather_tcp_listen_ipv4(0x7F000001u, 0, &listener, &port, &error) || error != 0) {
        return failed_send_result("ipv4 listen", error);
    }
    if (!feather_tcp_connect(port, &client, &error)) {
        failed = failed_send_result("ipv4 connect", error);
    }
    if (!failed && !feather_tcp_accept(listener, &server, &error)) {
        failed = failed_send_result("ipv4 accept", error);
    }

    if (server != 0) {
        feather_tcp_close(server, &error);
    }
    if (client != 0) {
        feather_tcp_close(client, &error);
    }
    if (listener != 0) {
        feather_tcp_close(listener, &error);
    }
    return failed;
}

int main(void) {
    int64_t error = 0;
    int failed = 0;
    failed += test_repeated_init_cleanup();

    if (!feather_tcp_init(&error)) {
        fprintf(stderr, "WSAStartup failed: %lld\n", (long long)error);
        return 1;
    }

    failed += test_partial_send();
    failed += test_failed_send();
    failed += test_shutdown_send();
    failed += test_set_timeouts_validation();
    failed += test_receive_timeout();
    failed += test_send_timeout();
    failed += test_client_disconnect_during_response();
    failed += test_listen_ipv4();

    if (!feather_tcp_cleanup(&error)) {
        fprintf(stderr, "WSACleanup failed: %lld\n", (long long)error);
        return 1;
    }

    if (failed != 0) {
        return 1;
    }
    printf("All TCP transport C tests passed\n");
    return 0;
}
