/*
 * SSD Emulation DPU Application - Fully Pre-allocated Buffers
 * All buffers pre-allocated at startup, no allocations in hot path
 */

#include <sched.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <doca_argp.h>
#include <doca_buf.h>
#include <doca_buf_inventory.h>
#include <doca_ctx.h>
#include <doca_dma.h>
#include <doca_log.h>
#include <doca_mmap.h>
#include <doca_pe.h>

#include "../common/dma_common.h"
#include "../common/ssd_common.h"
#include "../common/ssd_latency.h"
#include "../common/ssd_socket.h"

DOCA_LOG_REGISTER(SSD_DPU);

#define STORAGE_SIZE (1ULL << 30) /* 1GB storage */
#define DESC_BUF_SIZE (MAX_IO_DEPTH * sizeof(struct ssd_descriptor))

volatile bool force_quit = false;

/* Per-slot state */
struct slot_state {
  bool busy;
  uint64_t msg_id;
  int phase; /* 0=idle, 1=data_dma, 2=comp_dma */
};

/* Global state */
static struct dma_resources *g_resources;
static volatile struct ssd_descriptor *g_ring;
static struct slot_state *g_slots;
static int g_io_depth;
static size_t g_io_size;
static int g_cq_tail;
static uint64_t g_ops_completed;

/* Pre-allocated buffers per slot */
static struct doca_buf **g_storage_bufs;   /* Storage side for data DMA */
static struct doca_buf **g_host_data_bufs; /* Host side for data DMA */
static struct doca_buf **g_comp_src_bufs;  /* Completion source */
static struct doca_buf **g_comp_dst_bufs;  /* Completion dest (host CQ) */

/* Mmap bases for set_data */
static void *g_storage_base;
static uintptr_t g_host_data_base;

/* Pre-allocated completion staging area */
static struct ssd_completion *g_comp_staging;

static void signal_handler(int signum) {
  if (signum == SIGINT || signum == SIGTERM) {
    force_quit = true;
  }
}

/* Unified callback */
static void dma_callback(struct doca_dma_task_memcpy *task,
                         union doca_data task_user_data,
                         union doca_data ctx_user_data) {
  (void)ctx_user_data;
  int slot = (int)task_user_data.u64;
  struct doca_task *t = doca_dma_task_memcpy_as_task(task);

  if (g_slots[slot].phase == 1) {
    /* Data DMA complete */

    /* Clear ring entry NOW - this allows Host to resubmit safely */
    g_ring[slot].msg_id = 0;

    /* Transition to phase 2 */
    g_slots[slot].phase = 2;

    /* Prepare completion entry */
    g_comp_staging[slot].msg_id = g_slots[slot].msg_id;
    g_comp_staging[slot].status = 0;

    /* Set data for completion DMA */
    doca_buf_set_data(g_comp_src_bufs[slot], &g_comp_staging[slot],
                      sizeof(struct ssd_completion));
    doca_buf_reset_data_len(g_comp_dst_bufs[slot]);

    /* Reuse task for completion DMA */
    doca_dma_task_memcpy_set_src(task, g_comp_src_bufs[slot]);
    doca_dma_task_memcpy_set_dst(task, g_comp_dst_bufs[slot]);

    doca_error_t result = doca_task_submit(t);
    if (result != DOCA_SUCCESS) {
      printf("[DEBUG] Comp submit failed slot %d: %s\n", slot,
             doca_error_get_descr(result));
      fflush(stdout);
      goto finish_slot;
    }

    return;
  }

finish_slot:
  /* Completion DMA done (or error) - mark slot available for new work */
  g_slots[slot].busy = false;
  g_slots[slot].phase = 0;
  g_ops_completed++;

  /* Free the task */
  doca_task_free(t);
}

int main(int argc, char **argv) {
  printf("[DEBUG] ssd_dpu starting...\n");
  fflush(stdout);

  struct dma_config cfg = {0};
  struct dma_resources resources = {0};
  struct program_core_objects desc_state = {0};
  doca_error_t result;
  int client_fd = -1;
  struct doca_dma_config_packet my_pkg;
  struct doca_dma_config_packet host_data_pkg;
  struct doca_dma_config_packet host_cq_pkg;
  struct ssd_latency_config latency_cfg;

  void *desc_mem = NULL;
  void *storage_mem = NULL;
  void *comp_staging_mem = NULL;

  struct doca_mmap *host_data_mmap = NULL;
  struct doca_mmap *host_cq_mmap = NULL;
  struct doca_mmap *comp_local_mmap = NULL;

  strcpy(cfg.pci_address, "03:00.0");
  cfg.listen_port = 12345;
  cfg.io_size = 4096; /* Default IO size */
  ssd_latency_init_default(&latency_cfg);

  result = doca_argp_init("ssd_dpu", &cfg);
  if (result != DOCA_SUCCESS)
    return EXIT_FAILURE;
  result = register_dma_params(false);
  if (result != DOCA_SUCCESS)
    return EXIT_FAILURE;
  result = doca_argp_start(argc, argv);
  if (result != DOCA_SUCCESS)
    return EXIT_FAILURE;

  g_io_size = cfg.io_size > 0 ? cfg.io_size : 4096;
  printf("[DEBUG] PCI=%s, Port=%d, io_size=%zu\n", cfg.pci_address,
         cfg.listen_port, g_io_size);
  fflush(stdout);

  signal(SIGINT, signal_handler);
  signal(SIGTERM, signal_handler);

  /* Allocate DMA resources */
  result = allocate_dma_resources(cfg.pci_address, MAX_IO_DEPTH * 4, &resources,
                                  dma_callback);
  if (result != DOCA_SUCCESS) {
    printf("[DEBUG] allocate_dma_resources FAILED\n");
    return EXIT_FAILURE;
  }
  g_resources = &resources;

  /* Allocate memory */
  desc_mem = aligned_alloc(4096, DESC_BUF_SIZE);
  storage_mem = aligned_alloc(4096, STORAGE_SIZE);
  comp_staging_mem =
      aligned_alloc(4096, MAX_IO_DEPTH * sizeof(struct ssd_completion));
  if (!desc_mem || !storage_mem || !comp_staging_mem) {
    printf("[DEBUG] Memory alloc FAILED\n");
    goto cleanup;
  }
  memset(desc_mem, 0, DESC_BUF_SIZE);
  memset(storage_mem, 0xAA, STORAGE_SIZE);
  memset(comp_staging_mem, 0, MAX_IO_DEPTH * sizeof(struct ssd_completion));
  g_ring = (volatile struct ssd_descriptor *)desc_mem;
  g_comp_staging = (struct ssd_completion *)comp_staging_mem;
  g_storage_base = storage_mem;
  printf("[DEBUG] Memory OK\n");
  fflush(stdout);

  /* Create and export descriptor mmap */
  result = doca_mmap_create(&desc_state.src_mmap);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_add_dev(desc_state.src_mmap, resources.state.dev);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_set_permissions(desc_state.src_mmap,
                                     DOCA_ACCESS_FLAG_PCI_READ_WRITE |
                                         DOCA_ACCESS_FLAG_LOCAL_READ_WRITE);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_set_memrange(desc_state.src_mmap, desc_mem, DESC_BUF_SIZE);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_start(desc_state.src_mmap);
  if (result != DOCA_SUCCESS)
    goto cleanup;

  const void *export_desc;
  size_t export_desc_len;
  result = doca_mmap_export_pci(desc_state.src_mmap, resources.state.dev,
                                &export_desc, &export_desc_len);
  if (result != DOCA_SUCCESS)
    goto cleanup;

  /* Create storage mmap */
  result = doca_mmap_create(&resources.state.src_mmap);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_add_dev(resources.state.src_mmap, resources.state.dev);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_set_memrange(resources.state.src_mmap, storage_mem,
                                  STORAGE_SIZE);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_set_permissions(resources.state.src_mmap,
                                     DOCA_ACCESS_FLAG_LOCAL_READ_WRITE);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_start(resources.state.src_mmap);
  if (result != DOCA_SUCCESS)
    goto cleanup;

  /* Create completion staging mmap */
  result = doca_mmap_create(&comp_local_mmap);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_add_dev(comp_local_mmap, resources.state.dev);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_set_memrange(comp_local_mmap, comp_staging_mem,
                                  MAX_IO_DEPTH * sizeof(struct ssd_completion));
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_set_permissions(comp_local_mmap,
                                     DOCA_ACCESS_FLAG_LOCAL_READ_WRITE);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_mmap_start(comp_local_mmap);
  if (result != DOCA_SUCCESS)
    goto cleanup;

  /* Socket handshake */
  printf("[DEBUG] Waiting for connection on port %d...\n", cfg.listen_port);
  fflush(stdout);
  if (ssd_start_server(cfg.listen_port, &client_fd) != DOCA_SUCCESS) {
    printf("[DEBUG] Socket server FAILED\n");
    goto cleanup;
  }
  printf("[DEBUG] Host connected\n");
  fflush(stdout);

  /* Exchange mmap configs */
  my_pkg.addr = (uintptr_t)desc_mem;
  my_pkg.len = DESC_BUF_SIZE;
  my_pkg.export_desc_len = export_desc_len;
  memcpy(my_pkg.export_desc, export_desc, export_desc_len);
  ssd_send_config(client_fd, &my_pkg);

  if (ssd_recv_config(client_fd, &host_data_pkg) != DOCA_SUCCESS)
    goto cleanup;
  g_io_depth = host_data_pkg.io_depth > 0 ? host_data_pkg.io_depth : 16;
  if (g_io_depth > MAX_IO_DEPTH)
    g_io_depth = MAX_IO_DEPTH;
  g_host_data_base = host_data_pkg.addr;
  printf("[DEBUG] io_depth=%d, host_data_base=%lx\n", g_io_depth,
         g_host_data_base);
  fflush(stdout);

  if (ssd_recv_config(client_fd, &host_cq_pkg) != DOCA_SUCCESS)
    goto cleanup;

  /* Import host mmaps */
  result = doca_mmap_create_from_export(NULL, host_data_pkg.export_desc,
                                        host_data_pkg.export_desc_len,
                                        resources.state.dev, &host_data_mmap);
  if (result != DOCA_SUCCESS)
    goto cleanup;

  result = doca_mmap_create_from_export(NULL, host_cq_pkg.export_desc,
                                        host_cq_pkg.export_desc_len,
                                        resources.state.dev, &host_cq_mmap);
  if (result != DOCA_SUCCESS)
    goto cleanup;

  /* Start DMA context */
  result = doca_pe_connect_ctx(resources.state.pe, resources.state.ctx);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  result = doca_ctx_start(resources.state.ctx);
  if (result != DOCA_SUCCESS)
    goto cleanup;
  printf("[DEBUG] DMA context started\n");
  fflush(stdout);

  /* Allocate slot states */
  g_slots = calloc(g_io_depth, sizeof(struct slot_state));
  if (!g_slots)
    goto cleanup;

  /* Pre-allocate ALL buffers for each slot */
  g_storage_bufs = calloc(g_io_depth, sizeof(struct doca_buf *));
  g_host_data_bufs = calloc(g_io_depth, sizeof(struct doca_buf *));
  g_comp_src_bufs = calloc(g_io_depth, sizeof(struct doca_buf *));
  g_comp_dst_bufs = calloc(g_io_depth, sizeof(struct doca_buf *));
  if (!g_storage_bufs || !g_host_data_bufs || !g_comp_src_bufs ||
      !g_comp_dst_bufs)
    goto cleanup;

  printf("[DEBUG] Pre-allocating buffers for %d slots...\n", g_io_depth);
  fflush(stdout);

  for (int i = 0; i < g_io_depth; i++) {
    /* Storage buffer - covers full storage, we'll set_data to specific offset
     */
    result = doca_buf_inventory_buf_get_by_addr(
        resources.state.buf_inv, resources.state.src_mmap, storage_mem,
        STORAGE_SIZE, &g_storage_bufs[i]);
    if (result != DOCA_SUCCESS) {
      printf("[DEBUG] Failed to alloc storage_buf[%d]: %s\n", i,
             doca_error_get_descr(result));
      goto cleanup;
    }

    /* Host data buffer - covers full host data region */
    result = doca_buf_inventory_buf_get_by_addr(
        resources.state.buf_inv, host_data_mmap, (void *)g_host_data_base,
        host_data_pkg.len, &g_host_data_bufs[i]);
    if (result != DOCA_SUCCESS) {
      printf("[DEBUG] Failed to alloc host_data_buf[%d]: %s\n", i,
             doca_error_get_descr(result));
      goto cleanup;
    }

    /* Completion source buffer */
    result = doca_buf_inventory_buf_get_by_addr(
        resources.state.buf_inv, comp_local_mmap, &g_comp_staging[i],
        sizeof(struct ssd_completion), &g_comp_src_bufs[i]);
    if (result != DOCA_SUCCESS) {
      printf("[DEBUG] Failed to alloc comp_src_buf[%d]\n", i);
      goto cleanup;
    }

    /* Completion dest buffer */
    uintptr_t cq_addr = host_cq_pkg.addr + (i * sizeof(struct ssd_completion));
    result = doca_buf_inventory_buf_get_by_addr(
        resources.state.buf_inv, host_cq_mmap, (void *)cq_addr,
        sizeof(struct ssd_completion), &g_comp_dst_bufs[i]);
    if (result != DOCA_SUCCESS) {
      printf("[DEBUG] Failed to alloc comp_dst_buf[%d]\n", i);
      goto cleanup;
    }
  }
  printf("[DEBUG] All buffers pre-allocated\n");
  fflush(stdout);

  /* Initialize global state */
  g_cq_tail = 0;
  g_ops_completed = 0;

  printf("[DEBUG] Entering main loop...\n");
  fflush(stdout);

  time_t last_stats = time(NULL);

  while (!force_quit) {
    /* Scan for new descriptors */
    for (int slot = 0; slot < g_io_depth && !force_quit; slot++) {
      if (g_slots[slot].busy)
        continue;
      if (g_ring[slot].msg_id == 0)
        continue;

      uint64_t msg_id = g_ring[slot].msg_id;
      uint32_t op_type = g_ring[slot].op_type;
      uint64_t data_addr = g_ring[slot].data_addr;
      uint32_t data_len = g_ring[slot].data_len;

      if (data_len > STORAGE_SIZE || data_len == 0) {
        g_ring[slot].msg_id = 0;
        continue;
      }

      /* Mark slot as busy */
      g_slots[slot].busy = true;
      g_slots[slot].msg_id = msg_id;
      g_slots[slot].phase = 1; /* Data DMA phase */

      /* SSD latency emulation (ssd_apply_latency) is left out for maximum throughput */

      /* Set data pointers for pre-allocated buffers */
      /* Storage: use base + offset 0 for simplicity (or could use actual
       * offset) */
      /* Host data: use the address from descriptor */

      /* Create task for this operation */
      struct doca_dma_task_memcpy *task;
      union doca_data ud = {.u64 = slot};

      if (op_type == SSD_OP_READ) {
        /* Read: Storage -> Host */
        doca_buf_set_data(g_storage_bufs[slot], g_storage_base, data_len);
        doca_buf_reset_data_len(g_host_data_bufs[slot]);
        result = doca_dma_task_memcpy_alloc_init(
            resources.dma_ctx, g_storage_bufs[slot], g_host_data_bufs[slot], ud,
            &task);
      } else {
        /* Write: Host -> Storage */
        doca_buf_set_data(g_host_data_bufs[slot], (void *)data_addr, data_len);
        doca_buf_reset_data_len(g_storage_bufs[slot]);
        result = doca_dma_task_memcpy_alloc_init(
            resources.dma_ctx, g_host_data_bufs[slot], g_storage_bufs[slot], ud,
            &task);
      }

      if (result != DOCA_SUCCESS) {
        printf("[DEBUG] Task alloc failed slot %d: %s\n", slot,
               doca_error_get_descr(result));
        g_slots[slot].busy = false;
        g_ring[slot].msg_id = 0;
        continue;
      }

      result = doca_task_submit(doca_dma_task_memcpy_as_task(task));
      if (result != DOCA_SUCCESS) {
        printf("[DEBUG] Task submit failed slot %d: %s\n", slot,
               doca_error_get_descr(result));
        doca_task_free(doca_dma_task_memcpy_as_task(task));
        g_slots[slot].busy = false;
        g_ring[slot].msg_id = 0;
      }
    }

    /* Progress PE */
    doca_pe_progress(resources.state.pe);

    /* Stats */
    time_t now = time(NULL);
    if (now - last_stats >= 2) {
      int busy_count = 0;
      for (int i = 0; i < g_io_depth; i++)
        if (g_slots[i].busy)
          busy_count++;
      printf("[DPU] Ops: %lu, Busy: %d/%d\n", g_ops_completed, busy_count,
             g_io_depth);
      fflush(stdout);
      last_stats = now;
    }

    /* No yield - maximum throughput */
  }

  printf("[DEBUG] Exiting. Total ops: %lu\n", g_ops_completed);
  fflush(stdout);

cleanup:
  /* Cleanup buffers - only at end */
  for (int i = 0; i < g_io_depth; i++) {
    if (g_storage_bufs && g_storage_bufs[i])
      doca_buf_dec_refcount(g_storage_bufs[i], NULL);
    if (g_host_data_bufs && g_host_data_bufs[i])
      doca_buf_dec_refcount(g_host_data_bufs[i], NULL);
    if (g_comp_src_bufs && g_comp_src_bufs[i])
      doca_buf_dec_refcount(g_comp_src_bufs[i], NULL);
    if (g_comp_dst_bufs && g_comp_dst_bufs[i])
      doca_buf_dec_refcount(g_comp_dst_bufs[i], NULL);
  }
  free(g_storage_bufs);
  free(g_host_data_bufs);
  free(g_comp_src_bufs);
  free(g_comp_dst_bufs);
  free(g_slots);

  if (host_cq_mmap)
    doca_mmap_destroy(host_cq_mmap);
  if (host_data_mmap)
    doca_mmap_destroy(host_data_mmap);
  if (comp_local_mmap)
    doca_mmap_destroy(comp_local_mmap);
  if (desc_state.src_mmap)
    doca_mmap_destroy(desc_state.src_mmap);
  destroy_dma_resources(&resources);
  ssd_close_socket(client_fd);
  if (desc_mem)
    free(desc_mem);
  if (storage_mem)
    free(storage_mem);
  if (comp_staging_mem)
    free(comp_staging_mem);

  return 0;
}
