/*
 * Copyright (c) 2022-2023 NVIDIA CORPORATION AND AFFILIATES.  All rights
 * reserved.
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

#include <string.h>
#include <sys/types.h>
#include <unistd.h>

#include <doca_argp.h>
#include <doca_buf.h>
#include <doca_buf_inventory.h>
#include <doca_ctx.h>
#include <doca_dev.h>
#include <doca_dma.h>
#include <doca_error.h>
#include <doca_log.h>
#include <doca_mmap.h>
#include <doca_pe.h>

#include "dma_common.h"

DOCA_LOG_REGISTER(DMA_COMMON);

/*
 * ARGP Callback - Handle PCI device address parameter
 *
 * @param [in]: Input parameter
 * @config [in/out]: Program configuration context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
static doca_error_t pci_callback(void *param, void *config) {
  struct dma_config *conf = (struct dma_config *)config;
  const char *addr = (char *)param;
  int addr_len = strnlen(addr, DOCA_DEVINFO_PCI_ADDR_SIZE);

  /* Check using >= to make static code analysis satisfied */
  if (addr_len >= DOCA_DEVINFO_PCI_ADDR_SIZE) {
    DOCA_LOG_ERR("Entered device PCI address exceeding the maximum size of %d",
                 DOCA_DEVINFO_PCI_ADDR_SIZE - 1);
    return DOCA_ERROR_INVALID_VALUE;
  }

  /* The string will be '\0' terminated due to the strnlen check above */
  strncpy(conf->pci_address, addr, addr_len + 1);

  return DOCA_SUCCESS;
}

/*
 * ARGP Callback - Handle text to copy parameter
 *
 * @param [in]: Input parameter
 * @config [in/out]: Program configuration context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
static doca_error_t text_callback(void *param, void *config) {
  struct dma_config *conf = (struct dma_config *)config;
  const char *txt = (char *)param;
  int txt_len = strnlen(txt, MAX_TXT_SIZE);

  /* Check using >= to make static code analysis satisfied */
  if (txt_len >= MAX_TXT_SIZE) {
    DOCA_LOG_ERR("Entered text exceeded buffer size of: %d", MAX_USER_TXT_SIZE);
    return DOCA_ERROR_INVALID_VALUE;
  }

  /* The string will be '\0' terminated due to the strnlen check above */
  strncpy(conf->cpy_txt, txt, txt_len + 1);

  return DOCA_SUCCESS;
}

/*
 * ARGP Callback - Handle buffer len param
 *
 * @param [in]: Input parameter
 * @config [in/out]: Program configuration context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
static doca_error_t buf_len_callback(void *param, void *config) {
  struct dma_config *conf = (struct dma_config *)config;
  int size = *(int *)param;

  conf->buf_len = size;

  return DOCA_SUCCESS;
}

/*
 * ARGP Callback - Write param
 *
 * @param [in]: Input parameter
 * @config [in/out]: Program configuration context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
static doca_error_t write_callback(void *param, void *config) {
  struct dma_config *conf = (struct dma_config *)config;
  int val = *(bool *)param;

  conf->write = val;

  return DOCA_SUCCESS;
}

/*
 * ARGP Callback - Handle num threads
 *
 * @param [in]: Input parameter
 * @config [in/out]: Program configuration context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
static doca_error_t threads_callback(void *param, void *config) {
  struct dma_config *conf = (struct dma_config *)config;
  int val = *(int *)param;

  conf->threads = val;

  return DOCA_SUCCESS;
}

/*
 * ARGP Callback - Handle num tasks
 *
 * @param [in]: Input parameter
 * @config [in/out]: Program configuration context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
static doca_error_t tasks_callback(void *param, void *config) {
  struct dma_config *conf = (struct dma_config *)config;
  int val = *(int *)param;

  conf->num_tasks = val;

  return DOCA_SUCCESS;
}

/*
 * ARGP Callback - Handle num dma bufs
 *
 * @param [in]: Input parameter
 * @config [in/out]: Program configuration context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
static doca_error_t num_bufs_callback(void *param, void *config) {
  struct dma_config *conf = (struct dma_config *)config;
  int val = *(int *)param;

  conf->num_dma_buffers = val;

  return DOCA_SUCCESS;
}

/*
 * ARGP Callback - Handle num dma bufs
 *
 * @param [in]: Input parameter
 * @config [in/out]: Program configuration context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
static doca_error_t numa_node_callback(void *param, void *config) {
  struct dma_config *conf = (struct dma_config *)config;
  int val = *(int *)param;

  conf->numa_node = val;

  return DOCA_SUCCESS;
}

/*
 * ARGP Callback - Handle exported descriptor file path parameter
 *
 * @param [in]: Input parameter
 * @config [in/out]: Program configuration context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
static doca_error_t descriptor_path_callback(void *param, void *config) {
  struct dma_config *conf = (struct dma_config *)config;
  const char *path = (char *)param;
  int path_len = strnlen(path, MAX_ARG_SIZE);

  /* Check using >= to make static code analysis satisfied */
  if (path_len >= MAX_ARG_SIZE) {
    DOCA_LOG_ERR("Entered path exceeded buffer size: %d", MAX_USER_ARG_SIZE);
    return DOCA_ERROR_INVALID_VALUE;
  }

  if (access(path, F_OK | R_OK) != 0) {
    DOCA_LOG_ERR("Failed to find file path pointed by export descriptor: %s",
                 path);
    return DOCA_ERROR_INVALID_VALUE;
  }

  /* The string will be '\0' terminated due to the strnlen check above */
  strncpy(conf->export_desc_path, path, path_len + 1);

  return DOCA_SUCCESS;
}

/*
 * ARGP Callback - Handle buffer information file path parameter
 *
 * @param [in]: Input parameter
 * @config [in/out]: Program configuration context
 * @return: DOCA_SUCCESS on success and DOCA_ERROR otherwise
 */
static doca_error_t buf_info_path_callback(void *param, void *config) {
  struct dma_config *conf = (struct dma_config *)config;
  const char *path = (char *)param;
  int path_len = strnlen(path, MAX_ARG_SIZE);

  /* Check using >= to make static code analysis satisfied */
  if (path_len >= MAX_ARG_SIZE) {
    DOCA_LOG_ERR("Entered path exceeded buffer size: %d", MAX_USER_ARG_SIZE);
    return DOCA_ERROR_INVALID_VALUE;
  }

#ifdef DOCA_ARCH_DPU
  if (access(path, F_OK | R_OK) != 0) {
    DOCA_LOG_ERR("Failed to find file path pointed by buffer information: %s",
                 path);
    return DOCA_ERROR_INVALID_VALUE;
  }
#endif

  /* The string will be '\0' terminated due to the strnlen check above */
  strncpy(conf->buf_info_path, path, path_len + 1);

  return DOCA_SUCCESS;
}

/* SSD Emulation Callbacks */

static doca_error_t dpu_ip_cb(void *param, void *config) {
    struct dma_config *conf = (struct dma_config *)config;
    strncpy(conf->dpu_ip, (char *)param, 63);
    return DOCA_SUCCESS;
}
static doca_error_t dpu_port_cb(void *param, void *config) {
    struct dma_config *conf = (struct dma_config *)config;
    conf->dpu_port = *(int *)param;
    return DOCA_SUCCESS;
}
static doca_error_t listen_port_cb(void *param, void *config) {
    struct dma_config *conf = (struct dma_config *)config;
    conf->listen_port = *(int *)param;
    return DOCA_SUCCESS;
}
static doca_error_t io_depth_cb(void *param, void *config) {
    struct dma_config *conf = (struct dma_config *)config;
    conf->io_depth = *(int *)param;
    return DOCA_SUCCESS;
}
static doca_error_t rw_ratio_cb(void *param, void *config) {
    struct dma_config *conf = (struct dma_config *)config;
    conf->rw_ratio = *(int *)param;
    return DOCA_SUCCESS;
}
static doca_error_t io_size_cb(void *param, void *config) {
    struct dma_config *conf = (struct dma_config *)config;
    conf->io_size = *(int *)param;
    return DOCA_SUCCESS;
}
static doca_error_t duration_cb(void *param, void *config) {
    struct dma_config *conf = (struct dma_config *)config;
    conf->duration = *(int *)param;
    return DOCA_SUCCESS;
}

doca_error_t register_dma_params(bool is_remote) {
  doca_error_t result;
  struct doca_argp_param *pci_address_param, *cpy_txt_param,
      *export_desc_path_param, *buf_info_path_param, *buf_len_param,
      *write_param, *threads_param, *tasks_param, *num_bufs_param,
      *numa_node_param,
      *dpu_ip_param, *dpu_port_param, *listen_port_param,
      *io_depth_param, *rw_ratio_param, *io_size_param, *duration_param;

  /* Create and register PCI address param */
  result = doca_argp_param_create(&pci_address_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create ARGP param: %s",
                 doca_error_get_descr(result));
    return result;
  }
  doca_argp_param_set_short_name(pci_address_param, "p");
  doca_argp_param_set_long_name(pci_address_param, "pci-addr");
  doca_argp_param_set_description(pci_address_param,
                                  "DOCA DMA device PCI address");
  doca_argp_param_set_callback(pci_address_param, pci_callback);
  doca_argp_param_set_type(pci_address_param, DOCA_ARGP_TYPE_STRING);
  result = doca_argp_register_param(pci_address_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to register program param: %s",
                 doca_error_get_descr(result));
    return result;
  }

  /* Create and register text to copy param */
  result = doca_argp_param_create(&cpy_txt_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create ARGP param: %s",
                 doca_error_get_descr(result));
    return result;
  }
  doca_argp_param_set_short_name(cpy_txt_param, "t");
  doca_argp_param_set_long_name(cpy_txt_param, "text");
  doca_argp_param_set_description(cpy_txt_param,
                                  "Text to DMA copy from the Host to the DPU "
                                  "(relevant only on the Host side)");
  doca_argp_param_set_callback(cpy_txt_param, text_callback);
  doca_argp_param_set_type(cpy_txt_param, DOCA_ARGP_TYPE_STRING);
  result = doca_argp_register_param(cpy_txt_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to register program param: %s",
                 doca_error_get_descr(result));
    return result;
  }

  if (is_remote) {
    /* Create and register exported descriptor file path param */
    result = doca_argp_param_create(&export_desc_path_param);
    if (result != DOCA_SUCCESS) {
      DOCA_LOG_ERR("Failed to create ARGP param: %s",
                   doca_error_get_descr(result));
      return result;
    }
    doca_argp_param_set_short_name(export_desc_path_param, "dp");
    doca_argp_param_set_long_name(export_desc_path_param, "descriptor-path");
    doca_argp_param_set_description(
        export_desc_path_param,
        "Exported descriptor file path to save (Host) or to read from (DPU)");
    doca_argp_param_set_callback(export_desc_path_param,
                                 descriptor_path_callback);
    doca_argp_param_set_type(export_desc_path_param, DOCA_ARGP_TYPE_STRING);
    result = doca_argp_register_param(export_desc_path_param);
    if (result != DOCA_SUCCESS) {
      DOCA_LOG_ERR("Failed to register program param: %s",
                   doca_error_get_descr(result));
      return result;
    }

    /* Create and register buffer information file param */
    result = doca_argp_param_create(&buf_info_path_param);
    if (result != DOCA_SUCCESS) {
      DOCA_LOG_ERR("Failed to create ARGP param: %s",
                   doca_error_get_descr(result));
      return result;
    }
    doca_argp_param_set_short_name(buf_info_path_param, "bp");
    doca_argp_param_set_long_name(buf_info_path_param, "buffer-path");
    doca_argp_param_set_description(
        buf_info_path_param,
        "Buffer information file path to save (Host) or to read from (DPU)");
    doca_argp_param_set_callback(buf_info_path_param, buf_info_path_callback);
    doca_argp_param_set_type(buf_info_path_param, DOCA_ARGP_TYPE_STRING);
    result = doca_argp_register_param(buf_info_path_param);
    if (result != DOCA_SUCCESS) {
      DOCA_LOG_ERR("Failed to register program param: %s",
                   doca_error_get_descr(result));
      return result;
    }
  }

  /* Create and register buffer size param */
  result = doca_argp_param_create(&buf_len_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create ARGP param: %s",
                 doca_error_get_descr(result));
    return result;
  }
  doca_argp_param_set_short_name(buf_len_param, "s");
  doca_argp_param_set_long_name(buf_len_param, "buf-size");
  doca_argp_param_set_description(buf_len_param, "Buffer size in bytes");
  doca_argp_param_set_callback(buf_len_param, buf_len_callback);
  doca_argp_param_set_type(buf_len_param, DOCA_ARGP_TYPE_INT);
  result = doca_argp_register_param(buf_len_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to register program param: %s",
                 doca_error_get_descr(result));
    return result;
  }

  /* Create and register write param */
  result = doca_argp_param_create(&write_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create ARGP param: %s",
                 doca_error_get_descr(result));
    return result;
  }
  doca_argp_param_set_short_name(write_param, "w");
  doca_argp_param_set_long_name(write_param, "write");
  doca_argp_param_set_description(write_param, "Write or not");
  doca_argp_param_set_callback(write_param, write_callback);
  doca_argp_param_set_type(write_param, DOCA_ARGP_TYPE_BOOLEAN);
  result = doca_argp_register_param(write_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to register program param: %s",
                 doca_error_get_descr(result));
    return result;
  }

  /* Create and register threads param */
  result = doca_argp_param_create(&threads_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create ARGP param: %s",
                 doca_error_get_descr(result));
    return result;
  }
  doca_argp_param_set_short_name(threads_param, "n");
  doca_argp_param_set_long_name(threads_param, "threads");
  doca_argp_param_set_description(threads_param, "Number of threads");
  doca_argp_param_set_callback(threads_param, threads_callback);
  doca_argp_param_set_type(threads_param, DOCA_ARGP_TYPE_INT);
  result = doca_argp_register_param(threads_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to register program param: %s",
                 doca_error_get_descr(result));
    return result;
  }

  /* Create and register tasks param */
  result = doca_argp_param_create(&tasks_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create ARGP param: %s",
                 doca_error_get_descr(result));
    return result;
  }
  doca_argp_param_set_short_name(tasks_param, "i");
  doca_argp_param_set_long_name(tasks_param, "tasks");
  doca_argp_param_set_description(tasks_param, "Number of tasks");
  doca_argp_param_set_callback(tasks_param, tasks_callback);
  doca_argp_param_set_type(tasks_param, DOCA_ARGP_TYPE_INT);
  result = doca_argp_register_param(tasks_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to register program param: %s",
                 doca_error_get_descr(result));
    return result;
  }

  /* Create and register num bufs param */
  result = doca_argp_param_create(&num_bufs_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create ARGP param: %s",
                 doca_error_get_descr(result));
    return result;
  }
  doca_argp_param_set_short_name(num_bufs_param, "b");
  doca_argp_param_set_long_name(num_bufs_param, "bufs");
  doca_argp_param_set_description(num_bufs_param, "Number of dma buffers");
  doca_argp_param_set_callback(num_bufs_param, num_bufs_callback);
  doca_argp_param_set_type(num_bufs_param, DOCA_ARGP_TYPE_INT);
  result = doca_argp_register_param(num_bufs_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to register program param: %s",
                 doca_error_get_descr(result));
    return result;
  }

  /* Create and register numa node param */
  result = doca_argp_param_create(&numa_node_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create ARGP param: %s",
                 doca_error_get_descr(result));
    return result;
  }
  doca_argp_param_set_short_name(numa_node_param, "m");
  doca_argp_param_set_long_name(numa_node_param, "numa");
  doca_argp_param_set_description(numa_node_param,
                                  "Numa node to allocate buffers");
  doca_argp_param_set_callback(numa_node_param, numa_node_callback);
  doca_argp_param_set_type(numa_node_param, DOCA_ARGP_TYPE_INT);
  result = doca_argp_register_param(numa_node_param);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to register program param: %s",
                 doca_error_get_descr(result));
    return result;
  }

  /* Register SSD Params */
    doca_argp_param_create(&dpu_ip_param);
    doca_argp_param_set_long_name(dpu_ip_param, "dpu-ip");
    doca_argp_param_set_description(dpu_ip_param, "DPU IP Address");
    doca_argp_param_set_callback(dpu_ip_param, dpu_ip_cb);
    doca_argp_param_set_type(dpu_ip_param, DOCA_ARGP_TYPE_STRING);
    doca_argp_register_param(dpu_ip_param);

    doca_argp_param_create(&dpu_port_param);
    doca_argp_param_set_long_name(dpu_port_param, "dpu-port");
    doca_argp_param_set_description(dpu_port_param, "DPU TCP Port");
    doca_argp_param_set_callback(dpu_port_param, dpu_port_cb);
    doca_argp_param_set_type(dpu_port_param, DOCA_ARGP_TYPE_INT);
    doca_argp_register_param(dpu_port_param);

    doca_argp_param_create(&listen_port_param);
    doca_argp_param_set_long_name(listen_port_param, "listen-port"); // For DPU
    doca_argp_param_set_description(listen_port_param, "Listen Port");
    doca_argp_param_set_callback(listen_port_param, listen_port_cb);
    doca_argp_param_set_type(listen_port_param, DOCA_ARGP_TYPE_INT);
    doca_argp_register_param(listen_port_param);
    
    doca_argp_param_create(&io_depth_param);
    doca_argp_param_set_long_name(io_depth_param, "io-depth");
    doca_argp_param_set_description(io_depth_param, "IO Depth");
    doca_argp_param_set_callback(io_depth_param, io_depth_cb);
    doca_argp_param_set_type(io_depth_param, DOCA_ARGP_TYPE_INT);
    doca_argp_register_param(io_depth_param);

    doca_argp_param_create(&rw_ratio_param);
    doca_argp_param_set_long_name(rw_ratio_param, "rw-ratio");
    doca_argp_param_set_description(rw_ratio_param, "Read/Write Ratio");
    doca_argp_param_set_callback(rw_ratio_param, rw_ratio_cb);
    doca_argp_param_set_type(rw_ratio_param, DOCA_ARGP_TYPE_INT);
    doca_argp_register_param(rw_ratio_param);

    doca_argp_param_create(&io_size_param);
    doca_argp_param_set_long_name(io_size_param, "io-size");
    doca_argp_param_set_description(io_size_param, "IO Size");
    doca_argp_param_set_callback(io_size_param, io_size_cb);
    doca_argp_param_set_type(io_size_param, DOCA_ARGP_TYPE_INT);
    doca_argp_register_param(io_size_param);

    doca_argp_param_create(&duration_param);
    doca_argp_param_set_long_name(duration_param, "duration");
    doca_argp_param_set_description(duration_param, "Test Duration");
    doca_argp_param_set_callback(duration_param, duration_cb);
    doca_argp_param_set_type(duration_param, DOCA_ARGP_TYPE_INT);
    doca_argp_register_param(duration_param);

  return DOCA_SUCCESS;
}

/*
 * Memcpy task error callback
 *
 * @dma_task [in]: failed task
 * @task_user_data [in]: doca_data from the task
 * @ctx_user_data [in]: doca_data from the context
 */
static void dma_memcpy_error_callback(struct doca_dma_task_memcpy *dma_task,
                                      union doca_data task_user_data,
                                      union doca_data ctx_user_data) {
  struct dma_resources *resources = (struct dma_resources *)ctx_user_data.ptr;
  struct doca_task *task = doca_dma_task_memcpy_as_task(dma_task);
  doca_error_t result;

  /* Get the result of the task */
  result = doca_task_get_status(task);
  DOCA_LOG_ERR("DMA task failed: %s", doca_error_get_descr(result));

  /* Free task */
  doca_task_free(task);
  /* Decrement number of remaining tasks */
  --resources->num_remaining_tasks;
  /* Stop context once all tasks are completed */
  if (resources->num_remaining_tasks == 0)
    (void)doca_ctx_stop(resources->state.ctx);
}

/**
 * Callback triggered whenever DMA context state changes
 *
 * @user_data [in]: User data associated with the DMA context. Will hold struct
 * dma_resources *
 * @ctx [in]: The DMA context that had a state change
 * @prev_state [in]: Previous context state
 * @next_state [in]: Next context state (context is already in this state when
 * the callback is called)
 */
static void dma_state_changed_callback(const union doca_data user_data,
                                       struct doca_ctx *ctx,
                                       enum doca_ctx_states prev_state,
                                       enum doca_ctx_states next_state) {
  (void)ctx;
  (void)prev_state;

  switch (next_state) {
  case DOCA_CTX_STATE_IDLE:
    DOCA_LOG_INFO("DMA context has been stopped");
    break;
  case DOCA_CTX_STATE_STARTING:
    /**
     * The context is in starting state, this is unexpected for DMA.
     */
    DOCA_LOG_ERR(
        "DMA context entered into starting state. Unexpected transition");
    break;
  case DOCA_CTX_STATE_RUNNING:
    DOCA_LOG_INFO("DMA context is running");
    break;
  case DOCA_CTX_STATE_STOPPING:
    /**
     * doca_ctx_stop() has been called.
     * In this sample, this happens either due to a failure encountered, in
     * which case doca_pe_progress() will cause any inflight task to be flushed,
     * or due to the successful compilation of the sample flow. In both cases,
     * in this sample, doca_pe_progress() will eventually transition the context
     * to idle state.
     */
    DOCA_LOG_INFO("DMA context entered into stopping state. Any inflight tasks "
                  "will be flushed");
    break;
  default:
    break;
  }
}

doca_error_t
allocate_dma_resources(const char *pcie_addr, int num_bufs,
                       struct dma_resources *resources,
                       doca_dma_task_memcpy_completion_cb_t completion_cb) {
  memset(resources, 0, sizeof(*resources));
  /* Two buffers for source and destination */
  uint32_t max_bufs = 2 * num_bufs;
  union doca_data ctx_user_data = {0};
  struct program_core_objects *state = &resources->state;
  doca_error_t result, tmp_result;

  result =
      open_doca_device_with_pci(pcie_addr, &dma_task_is_supported, &state->dev);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to open DOCA device for DMA: %s",
                 doca_error_get_descr(result));
    return result;
  }

  result = create_core_objects(state, max_bufs);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create DOCA core objects: %s",
                 doca_error_get_descr(result));
    goto close_device;
  }

  result = doca_dma_create(state->dev, &resources->dma_ctx);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create DMA context: %s",
                 doca_error_get_descr(result));
    goto destroy_core_objects;
  }

  state->ctx = doca_dma_as_ctx(resources->dma_ctx);

  result =
      doca_ctx_set_state_changed_cb(state->ctx, dma_state_changed_callback);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Unable to set DMA state change callback: %s",
                 doca_error_get_descr(result));
    goto destroy_dma;
  }

  result = doca_dma_task_memcpy_set_conf(resources->dma_ctx, completion_cb,
                                         dma_memcpy_error_callback, 65536);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to set configurations for DMA memcpy task: %s",
                 doca_error_get_descr(result));
    goto destroy_dma;
  }

  // Dst buffers
  resources->dst_buffers = malloc(num_bufs * sizeof(struct doca_buf *));
  resources->src_buffers = malloc(num_bufs * sizeof(struct doca_buf *));

  /* Include resources in user data of context to be used in callbacks */
  ctx_user_data.ptr = resources;
  doca_ctx_set_user_data(state->ctx, ctx_user_data);

  return result;

destroy_dma:
  tmp_result = doca_dma_destroy(resources->dma_ctx);
  if (tmp_result != DOCA_SUCCESS) {
    DOCA_ERROR_PROPAGATE(result, tmp_result);
    DOCA_LOG_ERR("Failed to destroy DOCA DMA context: %s",
                 doca_error_get_descr(tmp_result));
  }
destroy_core_objects:
  tmp_result = destroy_core_objects(state);
  if (tmp_result != DOCA_SUCCESS) {
    DOCA_ERROR_PROPAGATE(result, tmp_result);
    DOCA_LOG_ERR("Failed to destroy DOCA core objects: %s",
                 doca_error_get_descr(tmp_result));
  }
close_device:
  tmp_result = doca_dev_close(state->dev);
  if (tmp_result != DOCA_SUCCESS) {
    DOCA_ERROR_PROPAGATE(result, tmp_result);
    DOCA_LOG_ERR("Failed to close DOCA device: %s",
                 doca_error_get_descr(tmp_result));
  }

  return result;
}

doca_error_t destroy_dma_resources(struct dma_resources *resources) {
  doca_error_t result, tmp_result;

  free(resources->dst_buffers);

  result = doca_dma_destroy(resources->dma_ctx);
  if (result != DOCA_SUCCESS)
    DOCA_LOG_ERR("Failed to destroy DOCA DMA context: %s",
                 doca_error_get_descr(result));

  tmp_result = destroy_core_objects(&resources->state);
  if (tmp_result != DOCA_SUCCESS) {
    DOCA_ERROR_PROPAGATE(result, tmp_result);
    DOCA_LOG_ERR("Failed to destroy DOCA core objects: %s",
                 doca_error_get_descr(tmp_result));
  }

  tmp_result = doca_dev_close(resources->state.dev);
  if (tmp_result != DOCA_SUCCESS) {
    DOCA_ERROR_PROPAGATE(result, tmp_result);
    DOCA_LOG_ERR("Failed to close DOCA device: %s",
                 doca_error_get_descr(tmp_result));
  }

  return result;
}

doca_error_t allocate_dma_host_resources(const char *pcie_addr,
                                         struct program_core_objects *state) {
  doca_error_t result, tmp_result;

  result =
      open_doca_device_with_pci(pcie_addr, &dma_task_is_supported, &state->dev);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to open DOCA device for DMA: %s",
                 doca_error_get_descr(result));
    return result;
  }

  result = doca_mmap_create(&state->src_mmap);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to create mmap: %s", doca_error_get_descr(result));
    goto close_device;
  }

  result = doca_mmap_add_dev(state->src_mmap, state->dev);
  if (result != DOCA_SUCCESS) {
    DOCA_LOG_ERR("Failed to add device to mmap: %s",
                 doca_error_get_descr(result));
    goto destroy_mmap;
  }

  return result;

destroy_mmap:
  tmp_result = doca_mmap_destroy(state->src_mmap);
  if (tmp_result != DOCA_SUCCESS) {
    DOCA_ERROR_PROPAGATE(result, tmp_result);
    DOCA_LOG_ERR("Failed to destroy DOCA mmap: %s",
                 doca_error_get_descr(tmp_result));
  }
close_device:
  tmp_result = doca_dev_close(state->dev);
  if (tmp_result != DOCA_SUCCESS) {
    DOCA_ERROR_PROPAGATE(result, tmp_result);
    DOCA_LOG_ERR("Failed to close DOCA device: %s",
                 doca_error_get_descr(tmp_result));
  }

  return result;
}

doca_error_t destroy_dma_host_resources(struct program_core_objects *state) {
  doca_error_t result, tmp_result;

  result = doca_mmap_destroy(state->src_mmap);
  if (result != DOCA_SUCCESS)
    DOCA_LOG_ERR("Failed to destroy DOCA mmap: %s",
                 doca_error_get_descr(result));

  tmp_result = doca_dev_close(state->dev);
  if (tmp_result != DOCA_SUCCESS) {
    DOCA_ERROR_PROPAGATE(result, tmp_result);
    DOCA_LOG_ERR("Failed to close DOCA device: %s",
                 doca_error_get_descr(tmp_result));
  }

  return result;
}

doca_error_t dma_task_is_supported(struct doca_devinfo *devinfo) {
  return doca_dma_cap_task_memcpy_is_supported(devinfo);
}
