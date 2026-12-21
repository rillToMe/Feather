#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include "tcp_transport.h"

#include <limits.h>
#include <stddef.h>
#include <string.h>
#include <winsock2.h>

static uint64_t feather_tcp_encode_socket(SOCKET socket_handle) {
    return (uint64_t)(uintptr_t)socket_handle + 1u;
}

static SOCKET feather_tcp_decode_handle(uint64_t handle) {
    return (SOCKET)(uintptr_t)(handle - 1u);
}

static int feather_tcp_is_valid_port(int32_t port, int allow_zero) {
    if (port < 0 || port > 65535) {
        return 0;
    }
    if (!allow_zero && port == 0) {
        return 0;
    }
    return 1;
}

typedef int (WSAAPI *feather_tcp_send_fn)(SOCKET, const char *, int, int);

static void feather_tcp_fill_loopback(
    struct sockaddr_in *address,
    int32_t port
) {
    memset(address, 0, sizeof(*address));
    address->sin_family = AF_INET;
    address->sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address->sin_port = htons((u_short)port);
}

static uint8_t feather_tcp_send_loop(
    SOCKET socket_handle,
    const uint8_t *data,
    int64_t len,
    int64_t *out_error,
    feather_tcp_send_fn send_fn
) {
    int64_t sent = 0;
    while (sent < len) {
        int64_t remaining = len - sent;
        int chunk = remaining > INT_MAX ? INT_MAX : (int)remaining;
        int written = send_fn(
            socket_handle,
            (const char *)(data + sent),
            chunk,
            0
        );
        if (written == SOCKET_ERROR) {
            int error_code = WSAGetLastError();
            if (error_code == WSAEINTR) {
                continue;
            }
            *out_error = (int64_t)error_code;
            return 0;
        }
        if (written <= 0) {
            *out_error = FEATHER_TCP_ERROR_SEND_FAILED;
            return 0;
        }
        sent += (int64_t)written;
    }
    return 1;
}

uint8_t feather_tcp_init(int64_t *out_error) {
    if (out_error == NULL) {
        return 0;
    }
    *out_error = FEATHER_TCP_ERROR_NONE;

    WSADATA data;
    int result = WSAStartup(MAKEWORD(2, 2), &data);
    if (result != 0) {
        *out_error = (int64_t)result;
        return 0;
    }
    if ((data.wVersion & 0xFF) != 2 || ((data.wVersion >> 8) & 0xFF) != 2) {
        WSACleanup();
        *out_error = WSAVERNOTSUPPORTED;
        return 0;
    }
    return 1;
}

uint8_t feather_tcp_cleanup(int64_t *out_error) {
    if (out_error == NULL) {
        return 0;
    }
    *out_error = FEATHER_TCP_ERROR_NONE;

    int result = WSACleanup();
    if (result == SOCKET_ERROR) {
        *out_error = (int64_t)WSAGetLastError();
        return 0;
    }
    return 1;
}

uint8_t feather_tcp_listen(
    int32_t port,
    uint64_t *out_handle,
    int32_t *out_port,
    int64_t *out_error
) {
    if (out_handle == NULL || out_port == NULL || out_error == NULL) {
        return 0;
    }
    *out_handle = 0;
    *out_port = 0;
    *out_error = FEATHER_TCP_ERROR_NONE;

    if (!feather_tcp_is_valid_port(port, 1)) {
        *out_error = FEATHER_TCP_ERROR_INVALID_PORT;
        return 0;
    }

    SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (listener == INVALID_SOCKET) {
        *out_error = (int64_t)WSAGetLastError();
        return 0;
    }

    struct sockaddr_in address;
    feather_tcp_fill_loopback(&address, port);

    if (bind(
        listener,
        (const struct sockaddr *)&address,
        (int)sizeof(address)
    ) == SOCKET_ERROR) {
        int error_code = WSAGetLastError();
        closesocket(listener);
        *out_error = (int64_t)error_code;
        return 0;
    }

    if (listen(listener, SOMAXCONN) == SOCKET_ERROR) {
        int error_code = WSAGetLastError();
        closesocket(listener);
        *out_error = (int64_t)error_code;
        return 0;
    }

    int address_length = (int)sizeof(address);
    memset(&address, 0, sizeof(address));
    if (getsockname(
        listener,
        (struct sockaddr *)&address,
        &address_length
    ) == SOCKET_ERROR) {
        int error_code = WSAGetLastError();
        closesocket(listener);
        *out_error = (int64_t)error_code;
        return 0;
    }
    if (address.sin_family != AF_INET) {
        closesocket(listener);
        *out_error = FEATHER_TCP_ERROR_INVALID_ARGUMENT;
        return 0;
    }

    *out_handle = feather_tcp_encode_socket(listener);
    *out_port = (int32_t)ntohs(address.sin_port);
    return 1;
}

uint8_t feather_tcp_accept(
    uint64_t listener_handle,
    uint64_t *out_handle,
    int64_t *out_error
) {
    if (out_handle == NULL || out_error == NULL) {
        return 0;
    }
    *out_handle = 0;
    *out_error = FEATHER_TCP_ERROR_NONE;

    if (listener_handle == 0) {
        *out_error = FEATHER_TCP_ERROR_INVALID_HANDLE;
        return 0;
    }

    SOCKET listener = feather_tcp_decode_handle(listener_handle);
    for (;;) {
        SOCKET connection = accept(listener, NULL, NULL);
        if (connection != INVALID_SOCKET) {
            *out_handle = feather_tcp_encode_socket(connection);
            return 1;
        }
        int error_code = WSAGetLastError();
        if (error_code == WSAEINTR) {
            continue;
        }
        *out_error = (int64_t)error_code;
        return 0;
    }
}

uint8_t feather_tcp_connect(
    int32_t port,
    uint64_t *out_handle,
    int64_t *out_error
) {
    if (out_handle == NULL || out_error == NULL) {
        return 0;
    }
    *out_handle = 0;
    *out_error = FEATHER_TCP_ERROR_NONE;

    if (!feather_tcp_is_valid_port(port, 0)) {
        *out_error = FEATHER_TCP_ERROR_INVALID_PORT;
        return 0;
    }

    SOCKET connection = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (connection == INVALID_SOCKET) {
        *out_error = (int64_t)WSAGetLastError();
        return 0;
    }

    struct sockaddr_in address;
    feather_tcp_fill_loopback(&address, port);

    if (connect(
        connection,
        (const struct sockaddr *)&address,
        (int)sizeof(address)
    ) == SOCKET_ERROR) {
        int error_code = WSAGetLastError();
        closesocket(connection);
        *out_error = (int64_t)error_code;
        return 0;
    }

    *out_handle = feather_tcp_encode_socket(connection);
    return 1;
}

int64_t feather_tcp_recv(
    uint64_t connection_handle,
    feather_tcp_slice_u8 buffer,
    int64_t *out_error
) {
    if (out_error == NULL) {
        return -1;
    }
    *out_error = FEATHER_TCP_ERROR_NONE;

    if (connection_handle == 0) {
        *out_error = FEATHER_TCP_ERROR_INVALID_HANDLE;
        return -1;
    }
    if (buffer.len <= 0 || buffer.data == NULL) {
        *out_error = FEATHER_TCP_ERROR_INVALID_ARGUMENT;
        return -1;
    }

    SOCKET connection = feather_tcp_decode_handle(connection_handle);
    int chunk = buffer.len > INT_MAX ? INT_MAX : (int)buffer.len;
    for (;;) {
        int received = recv(connection, (char *)buffer.data, chunk, 0);
        if (received == SOCKET_ERROR) {
            int error_code = WSAGetLastError();
            if (error_code == WSAEINTR) {
                continue;
            }
            *out_error = (int64_t)error_code;
            return -1;
        }
        return (int64_t)received;
    }
}

uint8_t feather_tcp_send(
    uint64_t connection_handle,
    feather_tcp_slice_u8 data,
    int64_t *out_error
) {
    if (out_error == NULL) {
        return 0;
    }
    *out_error = FEATHER_TCP_ERROR_NONE;

    if (connection_handle == 0) {
        *out_error = FEATHER_TCP_ERROR_INVALID_HANDLE;
        return 0;
    }
    if (data.len < 0 || (data.len > 0 && data.data == NULL)) {
        *out_error = FEATHER_TCP_ERROR_INVALID_ARGUMENT;
        return 0;
    }
    if (data.len == 0) {
        return 1;
    }

    SOCKET connection = feather_tcp_decode_handle(connection_handle);
    return feather_tcp_send_loop(
        connection,
        data.data,
        data.len,
        out_error,
        send
    );
}

uint8_t feather_tcp_close(uint64_t handle, int64_t *out_error) {
    if (out_error == NULL) {
        return 0;
    }
    *out_error = FEATHER_TCP_ERROR_NONE;

    if (handle == 0) {
        *out_error = FEATHER_TCP_ERROR_INVALID_HANDLE;
        return 0;
    }

    SOCKET socket_handle = feather_tcp_decode_handle(handle);
    if (closesocket(socket_handle) == SOCKET_ERROR) {
        *out_error = (int64_t)WSAGetLastError();
        return 0;
    }
    return 1;
}
