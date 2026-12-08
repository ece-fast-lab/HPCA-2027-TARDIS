/*
 * Copyright (c) 2024 NVIDIA CORPORATION AND AFFILIATES.  All rights reserved.
 *
 * Helper functions for TCP socket communication
 */

#ifndef SSD_SOCKET_H_
#define SSD_SOCKET_H_

#include <doca_error.h>
#include <stddef.h>
#include <stdbool.h>

#include "ssd_common.h"

/*
 * Start a TCP server and accept one connection
 *
 * @port [in]: Port to listen on
 * @client_fd [out]: File descriptor for the accepted connection
 * @return: DOCA_SUCCESS on success, DOCA_ERROR otherwise
 */
doca_error_t ssd_start_server(int port, int *client_fd);

/*
 * Connect to a TCP server
 *
 * @ip [in]: IP address of the server
 * @port [in]: Port to connect to
 * @sock_fd [out]: File descriptor for the connected socket
 * @return: DOCA_SUCCESS on success, DOCA_ERROR otherwise
 */
doca_error_t ssd_connect_server(const char *ip, int port, int *sock_fd);

/*
 * Connect to DPU (Wrapper for ssd_connect_server)
 */
doca_error_t ssd_connect_to_dpu(const char *ip, int port, int *sock_fd);

/*
 * Send a configuration packet
 *
 * @fd [in]: Socket file descriptor
 * @packet [in]: Packet to send
 * @return: DOCA_SUCCESS on success, DOCA_ERROR otherwise
 */
doca_error_t ssd_send_config(int fd, const struct doca_dma_config_packet *packet);

/*
 * Receive a configuration packet
 *
 * @fd [in]: Socket file descriptor
 * @packet [out]: Packet to receive into
 * @return: DOCA_SUCCESS on success, DOCA_ERROR otherwise
 */
doca_error_t ssd_recv_config(int fd, struct doca_dma_config_packet *packet);

/*
 * Close socket
 *
 * @fd [in]: Socket file descriptor
 */
void ssd_close_socket(int fd);

#endif /* SSD_SOCKET_H_ */
