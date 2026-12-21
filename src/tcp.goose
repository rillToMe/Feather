let TCP_ERROR_NONE = 0;
let TCP_ERROR_INVALID_PORT = -1;
let TCP_ERROR_INVALID_HANDLE = -2;
let TCP_ERROR_INVALID_ARGUMENT = -3;
let TCP_ERROR_SEND_FAILED = -4;

extern fn tcp_init(out_error: i64&) -> bool = "feather_tcp_init";
extern fn tcp_cleanup(out_error: i64&) -> bool = "feather_tcp_cleanup";
extern fn tcp_listen(
    port:       i32,
    out_handle: u64&,
    out_port:   i32&,
    out_error:  i64&,
) -> bool = "feather_tcp_listen";
extern fn tcp_accept(
    listener:   u64,
    out_handle: u64&,
    out_error:  i64&,
) -> bool = "feather_tcp_accept";
extern fn tcp_connect(
    port:       i32,
    out_handle: u64&,
    out_error:  i64&,
) -> bool = "feather_tcp_connect";
extern fn tcp_recv(
    connection: u64,
    buffer:     u8[:],
    out_error:  i64&,
) -> i64 = "feather_tcp_recv";
extern fn tcp_send(
    connection: u64,
    data:       const u8[:],
    out_error:  i64&,
) -> bool = "feather_tcp_send";
extern fn tcp_close(handle: u64, out_error: i64&) -> bool = "feather_tcp_close";
