#ifndef FEATHER_TCP_EVENT_H
#define FEATHER_TCP_EVENT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint8_t *data;
    int64_t len;
} feather_event_slice_u8;

typedef struct {
    uint64_t *data;
    int64_t len;
} feather_event_slice_u64;

enum {
    FEATHER_EVENT_ERROR_NONE = 0,
    FEATHER_EVENT_ERROR_INVALID_PORT = -1,
    FEATHER_EVENT_ERROR_INVALID_HANDLE = -2,
    FEATHER_EVENT_ERROR_INVALID_ARGUMENT = -3,
    FEATHER_EVENT_ERROR_INVALID_TIMEOUT = -4,
    FEATHER_EVENT_ERROR_TOO_MANY_HANDLES = -5
};

enum {
    FEATHER_EVENT_READABLE = 1,
    FEATHER_EVENT_WRITABLE = 2,
    FEATHER_EVENT_EXCEPTION = 4
};

#define FEATHER_EVENT_MAX_HANDLES 256u
#define FEATHER_EVENT_MAX_SEND_BUFFER_BYTES 1048576

uint8_t feather_event_init(int64_t *out_error);
uint8_t feather_event_cleanup(int64_t *out_error);
int64_t feather_event_now_ms(void);
uint8_t feather_event_listen(
    int32_t port,
    uint64_t *out_handle,
    int32_t *out_port,
    int64_t *out_error
);
uint8_t feather_event_listen_ipv4(
    uint32_t address_host_order,
    int32_t port,
    uint64_t *out_handle,
    int32_t *out_port,
    int64_t *out_error
);
int64_t feather_event_accept(
    uint64_t listener,
    uint64_t *out_handle,
    int64_t *out_error
);
uint8_t feather_event_poll(
    feather_event_slice_u64 handles,
    feather_event_slice_u8 interest,
    feather_event_slice_u8 readiness,
    int64_t timeout_ms,
    int64_t *out_ready_count,
    int64_t *out_error
);
int64_t feather_event_recv(
    uint64_t connection,
    feather_event_slice_u8 buffer,
    int64_t *out_error
);
int64_t feather_event_send(
    uint64_t connection,
    feather_event_slice_u8 data,
    int64_t *out_error
);
uint8_t feather_event_close(uint64_t handle, int64_t *out_error);
uint8_t feather_event_set_send_buffer(
    uint64_t handle,
    int32_t bytes,
    int64_t *out_error
);

#ifdef __cplusplus
}
#endif

#endif
