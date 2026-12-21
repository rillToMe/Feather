let TCP_ERROR_NONE = 0;
let TCP_ERROR_INVALID_PORT = -1;
let TCP_ERROR_INVALID_HANDLE = -2;
let TCP_ERROR_INVALID_ARGUMENT = -3;
let TCP_ERROR_SEND_FAILED = -4;
let TCP_ERROR_INVALID_TIMEOUT = -6;
let TCP_ERROR_TIMEOUT = 10060;
let TCP_DEFAULT_TIMEOUT_MS = 5000;

extern fn tcp_init(out_error: i64&) -> bool = "feather_tcp_init";
extern fn tcp_cleanup(out_error: i64&) -> bool = "feather_tcp_cleanup";
extern fn tcp_listen(
    port:       i32,
    out_handle: u64&,
    out_port:   i32&,
    out_error:  i64&,
) -> bool = "feather_tcp_listen";
extern fn tcp_listen_ipv4(
    address:    u32,
    port:       i32,
    out_handle: u64&,
    out_port:   i32&,
    out_error:  i64&,
) -> bool = "feather_tcp_listen_ipv4";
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
extern fn tcp_set_timeouts(
    handle:          u64,
    recv_timeout_ms: i32,
    send_timeout_ms: i32,
    out_error:       i64&,
) -> bool = "feather_tcp_set_timeouts";
extern fn tcp_now_ms() -> i64 = "feather_tcp_now_ms";
extern fn tcp_shutdown_send(handle: u64, out_error: i64&) -> bool = "feather_tcp_shutdown_send";
extern fn tcp_recv(
    connection: u64,
    buffer:     u8[:],
    out_error:  i64&,
) -> i64 = "feather_tcp_recv";
extern fn tcp_recv_until(
    connection:  u64,
    buffer:      u8[:],
    deadline_ms: i64,
    out_error:   i64&,
) -> i64 = "feather_tcp_recv_until";
extern fn tcp_send(
    connection: u64,
    data:       const u8[:],
    out_error:  i64&,
) -> bool = "feather_tcp_send";
extern fn tcp_close(handle: u64, out_error: i64&) -> bool = "feather_tcp_close";
