#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int send_all(SOCKET socket_handle, const char *data, int length) {
    int sent_total = 0;
    while (sent_total < length) {
        int sent = send(socket_handle, data + sent_total, length - sent_total, 0);
        if (sent <= 0) {
            return 0;
        }
        sent_total += sent;
    }
    return 1;
}

int main(int argc, char **argv) {
    int port = 18201;
    if (argc > 1) {
        char *end = NULL;
        long parsed = strtol(argv[1], &end, 10);
        if (end == argv[1] || *end != '\0' || parsed < 0 || parsed > 65535) {
            fprintf(stderr, "usage: native_baseline [port]\n");
            return 2;
        }
        port = (int)parsed;
    }

    WSADATA data;
    int startup = WSAStartup(MAKEWORD(2, 2), &data);
    if (startup != 0) {
        fprintf(stderr, "WSAStartup failed: %d\n", startup);
        return 1;
    }

    SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (listener == INVALID_SOCKET) {
        fprintf(stderr, "socket failed: %d\n", WSAGetLastError());
        WSACleanup();
        return 1;
    }
    BOOL exclusive = TRUE;
    setsockopt(listener, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (const char *)&exclusive, sizeof(exclusive));
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons((u_short)port);
    if (bind(listener, (const struct sockaddr *)&address, sizeof(address)) != 0 ||
        listen(listener, SOMAXCONN) != 0) {
        fprintf(stderr, "listen failed: %d\n", WSAGetLastError());
        closesocket(listener);
        WSACleanup();
        return 1;
    }

    struct sockaddr_in bound;
    int bound_length = (int)sizeof(bound);
    int bound_port = port;
    if (getsockname(listener, (struct sockaddr *)&bound, &bound_length) == 0) {
        bound_port = ntohs(bound.sin_port);
    }
    printf("NATIVE_BASELINE_READY port=%d\n", bound_port);
    fflush(stdout);

    const char *response =
        "HTTP/1.1 200 OK\r\n"
        "Connection: close\r\n"
        "Content-Length: 2\r\n"
        "\r\n"
        "ok";
    int response_length = (int)strlen(response);
    char input[8192];

    for (;;) {
        SOCKET client = accept(listener, NULL, NULL);
        if (client == INVALID_SOCKET) {
            break;
        }
        DWORD timeout_ms = 5000;
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, (const char *)&timeout_ms, sizeof(timeout_ms));
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, (const char *)&timeout_ms, sizeof(timeout_ms));
        int header_done = 0;
        for (int attempt = 0; attempt < 16 && !header_done; attempt++) {
            int received = recv(client, input, (int)sizeof(input), 0);
            if (received <= 0) {
                break;
            }
            for (int i = 0; i + 3 < received; i++) {
                if (input[i] == '\r' && input[i + 1] == '\n' &&
                    input[i + 2] == '\r' && input[i + 3] == '\n') {
                    header_done = 1;
                    break;
                }
            }
        }
        if (header_done) {
            send_all(client, response, response_length);
        }
        shutdown(client, SD_SEND);
        closesocket(client);
    }

    closesocket(listener);
    WSACleanup();
    return 0;
}
