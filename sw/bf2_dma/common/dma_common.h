/*
 * Copyright (c) 2022 NVIDIA CORPORATION AND AFFILIATES.  All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *     * Redistributions of source code must retain the above copyright notice,
 * this list of conditions and the following disclaimer.
 *     * Redistributions in binary form must reproduce the above copyright
 * notice, this list of conditions and the following disclaimer in the
 * documentation and/or other materials provided with the distribution.
 *     * Neither the name of the NVIDIA CORPORATION nor the names of its
 * contributors may be used to endorse or promote products derived from this
 * software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
 * ARE DISCLAIMED. IN NO EVENT SHALL NVIDIA CORPORATION BE LIABLE FOR ANY
 * DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 * (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
 * LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
 * ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TOR
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
 * SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 */

#ifndef DMA_COMMON_H_
#define DMA_COMMON_H_

#include <stdbool.h>
#include <stdint.h>
#include <time.h>
#include <unistd.h>

#include <doca_dma.h>
#include <doca_error.h>

#include "common.h"

#define MAX_USER_ARG_SIZE 256 /* Maximum size of user input argument */
#define MAX_ARG_SIZE                                                           \
  (MAX_USER_ARG_SIZE + 1)      /* Maximum size of input argument */
#define MAX_USER_TXT_SIZE 4096 /* Maximum size of user input text */
#define MAX_TXT_SIZE (MAX_USER_TXT_SIZE + 1) /* Maximum size of input text */
#define PAGE_SIZE sysconf(_SC_PAGESIZE)      /* Page size */
#define WORKQ_DEPTH 1024                     /* Work queue depth */

/* Configuration struct */
struct dma_config {
  char pci_address[DOCA_DEVINFO_PCI_ADDR_SIZE]; /* PCI device address */
  char cpy_txt[MAX_TXT_SIZE]; /* Text to copy between the two local buffers */
  char export_desc_path[MAX_ARG_SIZE]; /* Path to save/read the exported
                                          descriptor file */
  char buf_info_path[MAX_ARG_SIZE]; /* Path to save/read the buffer information
                                       file */
  size_t buf_len;                   /* Buffer length */
  bool write;          /* True if DPU is writing, false if reading */
  int threads;         /* Number of threads */
  int num_tasks;       /* Number of tasks */
  int num_dma_buffers; /* Number of DMA tasks buffers */
  int numa_node;       /* NUMA node */
  /* SSD Emulation Params */
  int io_depth;
  int rw_ratio;
  size_t io_size;
  int duration;
  char dpu_ip[64];
  int dpu_port;
  int listen_port;
};

struct thread_stats {
  uint64_t bytes_transferred;
  uint64_t operations_completed;
  uint64_t last_timestamp;
  int thread_id;
};

struct dma_resources {
  struct program_core_objects state; /* Core objects that manage our "state" */
  struct doca_dma *dma_ctx;          /* DOCA DMA context */
  size_t num_remaining_tasks;        /* Number of remaining tasks to process */
  size_t num_in_flight_tasks;        /* Num tasks owned by PE */
  bool run_infinitely;               /* Run infinite tasks */
  struct doca_buf **src_buffers;     /* SRC bufs */
  struct doca_buf **dst_buffers;     /* DST bufs */
  int num_dma_buffers;               /* Number of DMA tasks buffers */
  size_t buf_size;
  // Latency measurment
  uint64_t *submission_times; /* Array to store submission timestamps */
  uint64_t *completion_times; /* Array to store completion timestamps */
                              // Periodic stats
  struct thread_stats *stats;
};

// Indicate DMA should exit
extern volatile bool should_stop;

// Get timestamp in nanoseconds
static inline uint64_t get_timestamp(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000000000ULL + ts.tv_nsec;
}

/*
 * Register the command line parameters for the DOCA DMA samples
 *
 * @is_remote [in]: Indication for handling configuration parameters which are
 * needed when there is a remote side
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
doca_error_t register_dma_params(bool is_remote);

/*
 * Allocate DOCA DMA resources
 *
 * @pcie_addr [in]: PCIe address of device to open
 * @resources [out]: Structure containing all DMA resources
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
doca_error_t
allocate_dma_resources(const char *pcie_addr, int num_bufs,
                       struct dma_resources *resources,
                       doca_dma_task_memcpy_completion_cb_t completion_cb);

/*
 * Destroy DOCA DMA resources
 *
 * @resources [out]: Structure containing all DMA resources
 * @dma_ctx [in]: DOCA DMA context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
doca_error_t destroy_dma_resources(struct dma_resources *resources);

/*
 * Allocate DOCA DMA host resources
 *
 * @pcie_addr [in]: PCIe address of device to open
 * @state [out]: Structure containing all DOCA core structures
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
doca_error_t allocate_dma_host_resources(const char *pcie_addr,
                                         struct program_core_objects *state);

/*
 * Destroy DOCA DMA host resources
 *
 * @state [in]: Structure containing all DOCA core structures
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
doca_error_t destroy_dma_host_resources(struct program_core_objects *state);

/*
 * Check if given device is capable of executing a DMA memcpy task.
 *
 * @devinfo [in]: The DOCA device information
 * @return: DOCA_SUCCESS if the device supports DMA memcpy task and DOCA_ERROR
 * otherwise.
 */
doca_error_t dma_task_is_supported(struct doca_devinfo *devinfo);

/*
 * Initiates all DOCA core structures needed by the Host.
 *
 * @state [in]: Structure containing all DOCA core structures
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
doca_error_t host_init_core_objects(struct program_core_objects *state);

/*
 * Destroys all DOCA core structures
 *
 * @state [in]: Structure containing all DOCA core structures
 */
void host_destroy_core_objects(struct program_core_objects *state);

/*
 * Removes all DOCA core structures
 *
 * @state [in]: Structure containing all DOCA core structures
 * @dma_ctx [in]: DMA context
 */
void dma_cleanup(struct program_core_objects *state, struct doca_dma *dma_ctx);

#endif
