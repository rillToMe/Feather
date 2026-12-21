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

int main(void) {
    int64_t error = 0;
    if (!feather_tcp_init(&error)) {
        fprintf(stderr, "WSAStartup failed: %lld\n", (long long)error);
        return 1;
    }

    int failed = 0;
    failed += test_partial_send();
    failed += test_failed_send();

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
