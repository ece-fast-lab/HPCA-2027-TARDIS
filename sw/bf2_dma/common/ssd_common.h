/*
 * Copyright (c) 2024 NVIDIA CORPORATION AND AFFILIATES.  All rights reserved.
 *
 * SSD Emulation Protocol Common Header
 */

#ifndef SSD_COMMON_H_
#define SSD_COMMON_H_

#include <stdint.h>
#include <stdbool.h>
#include "dma_common.h"

#define SSD_DESC_SIZE 64
#define SSD_COMP_SIZE 16
#define MAX_IO_DEPTH 1024
#define CQ_ENTRIES 2048   /* Must be > MAX_IO_DEPTH to prevent overflow */
#define CQ_BUF_SIZE (CQ_ENTRIES * sizeof(struct ssd_completion))

/* Operation types */
typedef enum {
    SSD_OP_READ = 0,
    SSD_OP_WRITE = 1
} ssd_op_type_t;

/* SSD Descriptor (64 bytes) */
struct ssd_descriptor {
    uint64_t data_addr;    /* Address in Host memory for data */
    uint32_t data_len;     /* Length of data transfer */
    uint32_t op_type;      /* Read or Write */
    uint64_t msg_id;       /* Unique message ID for completion matching */
    uint8_t padding[40];   /* Pad to 64 bytes (24 used + 40 pad = 64) */
};

/* SSD Completion (16 bytes) */
struct ssd_completion {
    uint64_t msg_id;       /* ID of the completed descriptor */
    uint64_t status;       /* 0 for success, non-zero for error */
};

/* Pending I/O tracking for latency measurement */
struct pending_io {
    uint64_t msg_id;
    struct timespec submit_time;
    bool in_use;
};

/* Structure to aid in exchanging configuration over socket */
struct doca_dma_config_packet {
    uint64_t addr;          /* Base address of the exported memory region */
    uint64_t comp_addr;     /* Address of the completion queue (Host->DPU only) */
    size_t len;
    size_t export_desc_len;
    int io_depth;           /* Number of I/O slots (Host->DPU) */
    char export_desc[4096]; /* Max size for export descriptor */
};

/*
 * Configuration structure for Host parameters
 */
struct ssd_host_config {
    struct dma_config common; /* Inherit common dma config */
    int io_depth;             /* Number of parallel IOs */
    int rw_ratio;             /* Read percentage (0-100) */
    size_t io_size;           /* Size of each IO in bytes */
    int duration;             /* Duration in seconds to run */
    char dpu_ip[64];          /* IP address of the DPU */
    int dpu_port;             /* TCP port to connect to */
};

/*
 * Configuration structure for DPU parameters
 */
struct ssd_dpu_config {
    struct dma_config common;
    int listen_port;          /* TCP port to listen on */
};

#endif /* SSD_COMMON_H_ */
