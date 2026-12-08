/*
 * Copyright (c) 2024 NVIDIA CORPORATION AND AFFILIATES.  All rights reserved.
 *
 * Helper functions for TCP socket communication
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <doca_log.h>

#include "ssd_socket.h"

DOCA_LOG_REGISTER(SSD_SOCKET);

doca_error_t ssd_start_server(int port, int *client_fd) {
    int server_fd, new_socket;
    struct sockaddr_in address;
    int opt = 1;
    socklen_t addrlen = sizeof(address);

    if ((server_fd = socket(AF_INET, SOCK_STREAM, 0)) == 0) {
        DOCA_LOG_ERR("Socket creation failed");
        return DOCA_ERROR_IO_FAILED;
    }

    if (setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR | SO_REUSEPORT, &opt, sizeof(opt))) {
        DOCA_LOG_ERR("Setsockopt failed");
        close(server_fd);
        return DOCA_ERROR_IO_FAILED;
    }

    address.sin_family = AF_INET;
    address.sin_addr.s_addr = INADDR_ANY;
    address.sin_port = htons(port);

    if (bind(server_fd, (struct sockaddr *)&address, sizeof(address)) < 0) {
        DOCA_LOG_ERR("Bind failed");
        close(server_fd);
        return DOCA_ERROR_IO_FAILED;
    }

    if (listen(server_fd, 1) < 0) {
        DOCA_LOG_ERR("Listen failed");
        close(server_fd);
        return DOCA_ERROR_IO_FAILED;
    }

    DOCA_LOG_INFO("Waiting for connection on port %d...", port);
    if ((new_socket = accept(server_fd, (struct sockaddr *)&address, &addrlen)) < 0) {
        DOCA_LOG_ERR("Accept failed");
        close(server_fd);
        return DOCA_ERROR_IO_FAILED;
    }

    *client_fd = new_socket;
    close(server_fd); // We only accept one connection
    return DOCA_SUCCESS;
}

doca_error_t ssd_connect_server(const char *ip, int port, int *sock_fd) {
    int sock = 0;
    struct sockaddr_in serv_addr;

    if ((sock = socket(AF_INET, SOCK_STREAM, 0)) < 0) {
        DOCA_LOG_ERR("Socket creation error");
        return DOCA_ERROR_IO_FAILED;
    }

    serv_addr.sin_family = AF_INET;
    serv_addr.sin_port = htons(port);

    if (inet_pton(AF_INET, ip, &serv_addr.sin_addr) <= 0) {
        DOCA_LOG_ERR("Invalid address/ Address not supported");
        close(sock);
        return DOCA_ERROR_INVALID_VALUE;
    }

    if (connect(sock, (struct sockaddr *)&serv_addr, sizeof(serv_addr)) < 0) {
        DOCA_LOG_ERR("Connection Failed");
        close(sock);
        return DOCA_ERROR_IO_FAILED;
    }

    *sock_fd = sock;
    return DOCA_SUCCESS;
}

doca_error_t ssd_connect_to_dpu(const char *ip, int port, int *sock_fd) {
    return ssd_connect_server(ip, port, sock_fd);
}

doca_error_t ssd_send_config(int fd, const struct doca_dma_config_packet *packet) {
    size_t total_sent = 0;
    size_t to_send = sizeof(struct doca_dma_config_packet);
    const char *ptr = (const char *)packet;

    while (total_sent < to_send) {
        ssize_t sent = send(fd, ptr + total_sent, to_send - total_sent, 0);
        if (sent < 0) {
            DOCA_LOG_ERR("Send failed");
            return DOCA_ERROR_IO_FAILED;
        }
        total_sent += sent;
    }
    return DOCA_SUCCESS;
}

doca_error_t ssd_recv_config(int fd, struct doca_dma_config_packet *packet) {
    size_t total_read = 0;
    size_t to_read = sizeof(struct doca_dma_config_packet);
    char *ptr = (char *)packet;

    while (total_read < to_read) {
        ssize_t nread = read(fd, ptr + total_read, to_read - total_read);
        if (nread < 0) {
            DOCA_LOG_ERR("Read failed");
            return DOCA_ERROR_IO_FAILED;
        }
        if (nread == 0) {
            DOCA_LOG_ERR("Connection closed unexpectedly");
            return DOCA_ERROR_IO_FAILED;
        }
        total_read += nread;
    }
    return DOCA_SUCCESS;
}

void ssd_close_socket(int fd) {
    if (fd >= 0) {
        close(fd);
    }
}
