#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#ifndef FD_SETSIZE
#define FD_SETSIZE 256
#endif

#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <winsock2.h>
#include <windows.h>

#define PROBE_CONNECTIONS 64
#define PROBE_HANDLES (PROBE_CONNECTIONS + 1)
#define PROBE_ITERATIONS 5000

static double now_ms(void) {
    LARGE_INTEGER frequency;
    LARGE_INTEGER counter;
    QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&counter);
    return ((double)counter.QuadPart * 1000.0) / (double)frequency.QuadPart;
}

static int create_connection_pair(SOCKET listener, SOCKET *client_out, SOCKET *server_out) {
    SOCKET client = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (client == INVALID_SOCKET) {
        return 0;
    }
    struct sockaddr_in target;
    memset(&target, 0, sizeof(target));
    target.sin_family = AF_INET;
    target.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int address_length = (int)sizeof(target);
    if (getsockname(listener, (struct sockaddr *)&target, &address_length) == SOCKET_ERROR) {
        closesocket(client);
        return 0;
    }
    if (connect(client, (const struct sockaddr *)&target, (int)sizeof(target)) == SOCKET_ERROR) {
        closesocket(client);
        return 0;
    }
    SOCKET server = accept(listener, NULL, NULL);
    if (server == INVALID_SOCKET) {
        closesocket(client);
        return 0;
    }
    *client_out = client;
    *server_out = server;
    return 1;
}

static int poll_select(SOCKET *handles, int count, int timeout_ms) {
    fd_set readfds;
    fd_set exceptfds;
    FD_ZERO(&readfds);
    FD_ZERO(&exceptfds);
    for (int i = 0; i < count; i++) {
        FD_SET(handles[i], &readfds);
        FD_SET(handles[i], &exceptfds);
    }
    struct timeval timeout;
    timeout.tv_sec = timeout_ms / 1000;
    timeout.tv_usec = (timeout_ms % 1000) * 1000;
    int selected = select(0, &readfds, NULL, &exceptfds, &timeout);
    if (selected <= 0) {
        return selected;
    }
    int ready = 0;
    for (int i = 0; i < count; i++) {
        if (FD_ISSET(handles[i], &readfds) || FD_ISSET(handles[i], &exceptfds)) {
            ready += 1;
        }
    }
    return ready;
}

int main(void) {
    WSADATA data;
    int startup = WSAStartup(MAKEWORD(2, 2), &data);
    if (startup != 0) {
        fprintf(stderr, "WSAStartup failed: %d\n", startup);
        return 1;
    }

    SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (listener == INVALID_SOCKET) {
        fprintf(stderr, "listener socket failed: %d\n", WSAGetLastError());
        WSACleanup();
        return 1;
    }
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = 0;
    if (bind(listener, (const struct sockaddr *)&address, (int)sizeof(address)) == SOCKET_ERROR ||
        listen(listener, SOMAXCONN) == SOCKET_ERROR) {
        fprintf(stderr, "bind/listen failed: %d\n", WSAGetLastError());
        closesocket(listener);
        WSACleanup();
        return 1;
    }

    SOCKET clients[PROBE_CONNECTIONS];
    SOCKET servers[PROBE_CONNECTIONS];
    SOCKET handles[PROBE_HANDLES];
    handles[0] = listener;
    for (int i = 0; i < PROBE_CONNECTIONS; i++) {
        clients[i] = INVALID_SOCKET;
        servers[i] = INVALID_SOCKET;
    }
    for (int i = 0; i < PROBE_CONNECTIONS; i++) {
        if (!create_connection_pair(listener, &clients[i], &servers[i])) {
            fprintf(stderr, "connection pair %d failed: %d\n", i, WSAGetLastError());
            for (int j = 0; j < PROBE_CONNECTIONS; j++) {
                if (clients[j] != INVALID_SOCKET) closesocket(clients[j]);
                if (servers[j] != INVALID_SOCKET) closesocket(servers[j]);
            }
            closesocket(listener);
            WSACleanup();
            return 1;
        }
        handles[i + 1] = servers[i];
    }

    WSAPOLLFD pollfds[PROBE_HANDLES];
    for (int i = 0; i < PROBE_HANDLES; i++) {
        pollfds[i].fd = handles[i];
        pollfds[i].events = POLLRDNORM;
        pollfds[i].revents = 0;
    }

    const char byte = 'x';
    if (send(clients[37], &byte, 1, 0) != 1) {
        fprintf(stderr, "probe send failed: %d\n", WSAGetLastError());
        return 1;
    }

    int select_ready = poll_select(handles, PROBE_HANDLES, 1000);
    for (int i = 0; i < PROBE_HANDLES; i++) {
        pollfds[i].revents = 0;
    }
    int wsapoll_result = WSAPoll(pollfds, PROBE_HANDLES, 1000);
    int wsapoll_ready = 0;
    if (wsapoll_result > 0) {
        for (int i = 0; i < PROBE_HANDLES; i++) {
            if (pollfds[i].revents != 0) {
                wsapoll_ready += 1;
            }
        }
    }

    char drain_buffer[8];
    recv(servers[37], drain_buffer, (int)sizeof(drain_buffer), 0);

    double select_started = now_ms();
    for (int i = 0; i < PROBE_ITERATIONS; i++) {
        if (poll_select(handles, PROBE_HANDLES, 0) < 0) {
            fprintf(stderr, "select iteration failed: %d\n", WSAGetLastError());
            return 1;
        }
    }
    double select_elapsed = now_ms() - select_started;

    double wsapoll_started = now_ms();
    for (int i = 0; i < PROBE_ITERATIONS; i++) {
        for (int j = 0; j < PROBE_HANDLES; j++) {
            pollfds[j].revents = 0;
        }
        if (WSAPoll(pollfds, PROBE_HANDLES, 0) < 0) {
            fprintf(stderr, "WSAPoll iteration failed: %d\n", WSAGetLastError());
            return 1;
        }
    }
    double wsapoll_elapsed = now_ms() - wsapoll_started;

    printf(
        "BACKEND_PROBE handles=%d iterations=%d select_avg_us=%.3f wsapoll_avg_us=%.3f select_ready=%d wsapoll_ready=%d\n",
        PROBE_HANDLES,
        PROBE_ITERATIONS,
        (select_elapsed * 1000.0) / (double)PROBE_ITERATIONS,
        (wsapoll_elapsed * 1000.0) / (double)PROBE_ITERATIONS,
        select_ready,
        wsapoll_ready
    );

    for (int i = 0; i < PROBE_CONNECTIONS; i++) {
        closesocket(clients[i]);
        closesocket(servers[i]);
    }
    closesocket(listener);
    WSACleanup();
    return (select_ready == 1 && wsapoll_ready == 1) ? 0 : 1;
}
