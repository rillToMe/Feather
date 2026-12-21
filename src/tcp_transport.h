#ifndef FEATHER_TCP_TRANSPORT_H
#define FEATHER_TCP_TRANSPORT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint8_t *data;
    int64_t len;
} feather_tcp_slice_u8;

enum {
    FEATHER_TCP_ERROR_NONE = 0,
    FEATHER_TCP_ERROR_INVALID_PORT = -1,
    FEATHER_TCP_ERROR_INVALID_HANDLE = -2,
    FEATHER_TCP_ERROR_INVALID_ARGUMENT = -3,
    FEATHER_TCP_ERROR_SEND_FAILED = -4,
    FEATHER_TCP_ERROR_INVALID_TIMEOUT = -6
};

#define FEATHER_TCP_DEFAULT_TIMEOUT_MS 5000u

uint8_t feather_tcp_init(int64_t *out_error);
uint8_t feather_tcp_cleanup(int64_t *out_error);
uint8_t feather_tcp_listen(
    int32_t port,
    uint64_t *out_handle,
    int32_t *out_port,
    int64_t *out_error
);
uint8_t feather_tcp_listen_ipv4(
    uint32_t address_host_order,
    int32_t port,
    uint64_t *out_handle,
    int32_t *out_port,
    int64_t *out_error
);
uint8_t feather_tcp_accept(
    uint64_t listener,
    uint64_t *out_handle,
    int64_t *out_error
);
uint8_t feather_tcp_connect(
    int32_t port,
    uint64_t *out_handle,
    int64_t *out_error
);
uint8_t feather_tcp_set_timeouts(
    uint64_t handle,
    int32_t recv_timeout_ms,
    int32_t send_timeout_ms,
    int64_t *out_error
);
int64_t feather_tcp_now_ms(void);
uint8_t feather_tcp_shutdown_send(uint64_t handle, int64_t *out_error);
int64_t feather_tcp_recv(
    uint64_t connection,
    feather_tcp_slice_u8 buffer,
    int64_t *out_error
);
int64_t feather_tcp_recv_until(
    uint64_t connection,
    feather_tcp_slice_u8 buffer,
    int64_t deadline_ms,
    int64_t *out_error
);
uint8_t feather_tcp_send(
    uint64_t connection,
    feather_tcp_slice_u8 data,
    int64_t *out_error
);
uint8_t feather_tcp_close(uint64_t handle, int64_t *out_error);

#ifdef __cplusplus
}
#endif

#endif
