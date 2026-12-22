#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#ifndef FD_SETSIZE
#define FD_SETSIZE 256
#endif

#include <limits.h>
#include <stddef.h>
#include <string.h>
#include <winsock2.h>
#include <windows.h>

#include "tcp_event.h"

_Static_assert(FD_SETSIZE == FEATHER_EVENT_MAX_HANDLES, "FD_SETSIZE must match the event handle limit");

static uint64_t feather_event_encode_socket(SOCKET socket_handle) {
    return (uint64_t)(uintptr_t)socket_handle + 1u;
}

static SOCKET feather_event_decode_handle(uint64_t handle) {
    return (SOCKET)(uintptr_t)(handle - 1u);
}

static int feather_event_is_valid_port(int32_t port, int allow_zero) {
    if (port < 0 || port > 65535) {
        return 0;
    }
    if (!allow_zero && port == 0) {
        return 0;
    }
    return 1;
}

static uint8_t feather_event_set_nonblocking(SOCKET socket_handle, int64_t *out_error) {
    u_long enabled = 1;
    if (ioctlsocket(socket_handle, FIONBIO, &enabled) == SOCKET_ERROR) {
        *out_error = (int64_t)WSAGetLastError();
        return 0;
    }
    return 1;
}

uint8_t feather_event_init(int64_t *out_error) {
    if (out_error == NULL) {
        return 0;
    }
    *out_error = FEATHER_EVENT_ERROR_NONE;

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

uint8_t feather_event_cleanup(int64_t *out_error) {
    if (out_error == NULL) {
        return 0;
    }
    *out_error = FEATHER_EVENT_ERROR_NONE;

    int result = WSACleanup();
    if (result == SOCKET_ERROR) {
        *out_error = (int64_t)WSAGetLastError();
        return 0;
    }
    return 1;
}

int64_t feather_event_now_ms(void) {
    return (int64_t)GetTickCount64();
}

static uint8_t feather_event_listen_at(
    uint32_t address_host_order,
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
    *out_error = FEATHER_EVENT_ERROR_NONE;

    if (!feather_event_is_valid_port(port, 1)) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_PORT;
        return 0;
    }

    SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (listener == INVALID_SOCKET) {
        *out_error = (int64_t)WSAGetLastError();
        return 0;
    }

    BOOL exclusive = TRUE;
    if (setsockopt(
        listener,
        SOL_SOCKET,
        SO_EXCLUSIVEADDRUSE,
        (const char *)&exclusive,
        (int)sizeof(exclusive)
    ) == SOCKET_ERROR) {
        int error_code = WSAGetLastError();
        closesocket(listener);
        *out_error = (int64_t)error_code;
        return 0;
    }

    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(address_host_order);
    address.sin_port = htons((u_short)port);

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

    if (!feather_event_set_nonblocking(listener, out_error)) {
        closesocket(listener);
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
        *out_error = FEATHER_EVENT_ERROR_INVALID_ARGUMENT;
        return 0;
    }

    *out_handle = feather_event_encode_socket(listener);
    *out_port = (int32_t)ntohs(address.sin_port);
    return 1;
}

uint8_t feather_event_listen(
    int32_t port,
    uint64_t *out_handle,
    int32_t *out_port,
    int64_t *out_error
) {
    return feather_event_listen_at(
        (uint32_t)INADDR_LOOPBACK,
        port,
        out_handle,
        out_port,
        out_error
    );
}

uint8_t feather_event_listen_ipv4(
    uint32_t address_host_order,
    int32_t port,
    uint64_t *out_handle,
    int32_t *out_port,
    int64_t *out_error
) {
    return feather_event_listen_at(
        address_host_order,
        port,
        out_handle,
        out_port,
        out_error
    );
}

int64_t feather_event_accept(
    uint64_t listener,
    uint64_t *out_handle,
    int64_t *out_error
) {
    if (out_handle == NULL || out_error == NULL) {
        return -1;
    }
    *out_handle = 0;
    *out_error = FEATHER_EVENT_ERROR_NONE;

    if (listener == 0) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_HANDLE;
        return -1;
    }

    SOCKET raw_listener = feather_event_decode_handle(listener);
    for (;;) {
        SOCKET connection = accept(raw_listener, NULL, NULL);
        if (connection == INVALID_SOCKET) {
            int error_code = WSAGetLastError();
            if (error_code == WSAEINTR) {
                continue;
            }
            if (error_code == WSAEWOULDBLOCK) {
                return 0;
            }
            *out_error = (int64_t)error_code;
            return -1;
        }
        if (!feather_event_set_nonblocking(connection, out_error)) {
            closesocket(connection);
            return -1;
        }
        *out_handle = feather_event_encode_socket(connection);
        return 1;
    }
}

uint8_t feather_event_poll(
    feather_event_slice_u64 handles,
    feather_event_slice_u8 interest,
    feather_event_slice_u8 readiness,
    int64_t timeout_ms,
    int64_t *out_ready_count,
    int64_t *out_error
) {
    if (out_ready_count == NULL || out_error == NULL) {
        return 0;
    }
    *out_ready_count = 0;
    *out_error = FEATHER_EVENT_ERROR_NONE;

    if (handles.len < 0 || interest.len < 0 || readiness.len < 0) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_ARGUMENT;
        return 0;
    }
    if (handles.len > (int64_t)FEATHER_EVENT_MAX_HANDLES) {
        *out_error = FEATHER_EVENT_ERROR_TOO_MANY_HANDLES;
        return 0;
    }
    if (interest.len < handles.len || readiness.len < handles.len) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_ARGUMENT;
        return 0;
    }
    if (handles.len > 0 && handles.data == NULL) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_ARGUMENT;
        return 0;
    }
    if (interest.len > 0 && interest.data == NULL) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_ARGUMENT;
        return 0;
    }
    if (readiness.len > 0 && readiness.data == NULL) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_ARGUMENT;
        return 0;
    }
    if (timeout_ms < 0 || timeout_ms > 86400000) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_TIMEOUT;
        return 0;
    }

    for (int64_t i = 0; i < handles.len; i++) {
        if (handles.data[i] == 0 || (interest.data[i] & 3u) != interest.data[i]) {
            *out_error = handles.data[i] == 0
                ? FEATHER_EVENT_ERROR_INVALID_HANDLE
                : FEATHER_EVENT_ERROR_INVALID_ARGUMENT;
            return 0;
        }
        readiness.data[i] = 0;
    }

    if (handles.len == 0) {
        if (timeout_ms > 0) {
            Sleep((DWORD)timeout_ms);
        }
        return 1;
    }

    fd_set readfds;
    fd_set writefds;
    fd_set exceptfds;
    FD_ZERO(&readfds);
    FD_ZERO(&writefds);
    FD_ZERO(&exceptfds);

    for (int64_t i = 0; i < handles.len; i++) {
        SOCKET socket_handle = feather_event_decode_handle(handles.data[i]);
        if ((interest.data[i] & FEATHER_EVENT_READABLE) != 0) {
            FD_SET(socket_handle, &readfds);
        }
        if ((interest.data[i] & FEATHER_EVENT_WRITABLE) != 0) {
            FD_SET(socket_handle, &writefds);
        }
        FD_SET(socket_handle, &exceptfds);
    }

    struct timeval timeout;
    timeout.tv_sec = (long)(timeout_ms / 1000);
    timeout.tv_usec = (long)((timeout_ms % 1000) * 1000);

    int selected = select(0, &readfds, &writefds, &exceptfds, &timeout);
    if (selected == 0) {
        return 1;
    }
    if (selected == SOCKET_ERROR) {
        *out_error = (int64_t)WSAGetLastError();
        return 0;
    }

    int64_t ready_count = 0;
    for (int64_t i = 0; i < handles.len; i++) {
        SOCKET socket_handle = feather_event_decode_handle(handles.data[i]);
        uint8_t mask = 0;
        if ((interest.data[i] & FEATHER_EVENT_READABLE) != 0 && FD_ISSET(socket_handle, &readfds)) {
            mask |= FEATHER_EVENT_READABLE;
        }
        if ((interest.data[i] & FEATHER_EVENT_WRITABLE) != 0 && FD_ISSET(socket_handle, &writefds)) {
            mask |= FEATHER_EVENT_WRITABLE;
        }
        if (FD_ISSET(socket_handle, &exceptfds)) {
            mask |= FEATHER_EVENT_EXCEPTION;
        }
        readiness.data[i] = mask;
        if (mask != 0) {
            ready_count += 1;
        }
    }
    *out_ready_count = ready_count;
    return 1;
}

int64_t feather_event_recv(
    uint64_t connection,
    feather_event_slice_u8 buffer,
    int64_t *out_error
) {
    if (out_error == NULL) {
        return -1;
    }
    *out_error = FEATHER_EVENT_ERROR_NONE;

    if (connection == 0) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_HANDLE;
        return -1;
    }
    if (buffer.len <= 0 || buffer.data == NULL) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_ARGUMENT;
        return -1;
    }

    SOCKET socket_handle = feather_event_decode_handle(connection);
    int chunk = buffer.len > INT_MAX ? INT_MAX : (int)buffer.len;
    for (;;) {
        int received = recv(socket_handle, (char *)buffer.data, chunk, 0);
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

int64_t feather_event_send(
    uint64_t connection,
    feather_event_slice_u8 data,
    int64_t *out_error
) {
    if (out_error == NULL) {
        return -1;
    }
    *out_error = FEATHER_EVENT_ERROR_NONE;

    if (connection == 0) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_HANDLE;
        return -1;
    }
    if (data.len < 0 || (data.len > 0 && data.data == NULL)) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_ARGUMENT;
        return -1;
    }
    if (data.len == 0) {
        return 0;
    }

    SOCKET socket_handle = feather_event_decode_handle(connection);
    int chunk = data.len > INT_MAX ? INT_MAX : (int)data.len;
    for (;;) {
        int sent = send(socket_handle, (const char *)data.data, chunk, 0);
        if (sent == SOCKET_ERROR) {
            int error_code = WSAGetLastError();
            if (error_code == WSAEINTR) {
                continue;
            }
            *out_error = (int64_t)error_code;
            return -1;
        }
        return (int64_t)sent;
    }
}

uint8_t feather_event_set_send_buffer(
    uint64_t handle,
    int32_t bytes,
    int64_t *out_error
) {
    if (out_error == NULL) {
        return 0;
    }
    *out_error = FEATHER_EVENT_ERROR_NONE;

    if (handle == 0) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_HANDLE;
        return 0;
    }
    if (bytes <= 0 || bytes > FEATHER_EVENT_MAX_SEND_BUFFER_BYTES) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_ARGUMENT;
        return 0;
    }

    SOCKET socket_handle = feather_event_decode_handle(handle);
    if (setsockopt(
        socket_handle,
        SOL_SOCKET,
        SO_SNDBUF,
        (const char *)&bytes,
        (int)sizeof(bytes)
    ) == SOCKET_ERROR) {
        *out_error = (int64_t)WSAGetLastError();
        return 0;
    }
    return 1;
}

uint8_t feather_event_close(uint64_t handle, int64_t *out_error) {
    if (out_error == NULL) {
        return 0;
    }
    *out_error = FEATHER_EVENT_ERROR_NONE;

    if (handle == 0) {
        *out_error = FEATHER_EVENT_ERROR_INVALID_HANDLE;
        return 0;
    }

    SOCKET socket_handle = feather_event_decode_handle(handle);
    if (closesocket(socket_handle) == SOCKET_ERROR) {
        *out_error = (int64_t)WSAGetLastError();
        return 0;
    }
    return 1;
}
