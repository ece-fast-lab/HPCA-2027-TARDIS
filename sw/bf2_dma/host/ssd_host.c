/*
 * SSD Emulation Host - FIO-style: resubmit on completion
 */

#include <float.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sched.h>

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

DOCA_LOG_REGISTER(SSD_HOST);

#define DESC_BUF_SIZE (MAX_IO_DEPTH * sizeof(struct ssd_descriptor))
#define DATA_BUF_SIZE (64 * 1024 * 1024)
#define STATS_INTERVAL 2

volatile bool force_quit = false;

static void signal_handler(int signum) {
  if (signum == SIGINT || signum == SIGTERM) {
    force_quit = true;
  }
}

/* Completion callback for descriptor DMA */
static void dma_completion_cb(struct doca_dma_task_memcpy *task,
                              union doca_data task_user_data,
                              union doca_data ctx_user_data) {
  (void)task_user_data;
  struct dma_resources *resources = (struct dma_resources *)ctx_user_data.ptr;
  struct doca_task *t = doca_dma_task_memcpy_as_task(task);
  resources->num_remaining_tasks--;
  doca_task_free(t);
}

static double get_elapsed_us(struct timespec *start, struct timespec *end) {
  return (end->tv_sec - start->tv_sec) * 1000000.0 +
         (end->tv_nsec - start->tv_nsec) / 1000.0;
}

int main(int argc, char **argv) {
  printf("[DEBUG] ssd_host starting...\n");
  fflush(stdout);

  struct dma_config cfg = {0};
  struct dma_resources resources = {0};
  doca_error_t result;
  int sock_fd = -1;
  struct doca_dma_config_packet dpu_pkg;
  struct doca_dma_config_packet my_pkg;

  struct doca_mmap *desc_remote_mmap = NULL;
  struct doca_mmap *data_mmap = NULL;
  struct doca_mmap *cq_mmap = NULL;

  struct doca_buf *desc_local_buf = NULL;
  struct doca_buf **desc_remote_bufs = NULL;

  void *desc_mem = NULL;
  void *data_mem = NULL;
  void *cq_mem = NULL;

  struct pending_io *pending = NULL;

  /* Stats */
  uint64_t total_ops = 0;
  uint64_t interval_ops = 0;
  uint64_t read_ops = 0;
  uint64_t write_ops = 0;
  double total_latency_us = 0;
  double interval_latency_us = 0;
  double min_latency_us = DBL_MAX;
  double max_latency_us = 0;

  /* Defaults */
  strcpy(cfg.pci_address, "34:00.0");
  cfg.dpu_port = 12345;
  strcpy(cfg.dpu_ip, "127.0.0.1");
  cfg.io_depth = 16;
  cfg.io_size = 4096;
  cfg.rw_ratio = 50;
  cfg.duration = 10;

  result = doca_argp_init("ssd_host", &cfg);
  if (result != DOCA_SUCCESS) return EXIT_FAILURE;
  result = register_dma_params(false);
  if (result != DOCA_SUCCESS) return EXIT_FAILURE;
  result = doca_argp_start(argc, argv);
  if (result != DOCA_SUCCESS) return EXIT_FAILURE;

  if (cfg.io_depth > MAX_IO_DEPTH) cfg.io_depth = MAX_IO_DEPTH;
  
  printf("[DEBUG] PCI=%s, DPU=%s:%d, io_depth=%d\n", 
         cfg.pci_address, cfg.dpu_ip, cfg.dpu_port, cfg.io_depth);
  fflush(stdout);

  signal(SIGINT, signal_handler);
  signal(SIGTERM, signal_handler);

  result = allocate_dma_resources(cfg.pci_address, cfg.io_depth * 4, &resources, dma_completion_cb);
  if (result != DOCA_SUCCESS) return EXIT_FAILURE;

  desc_mem = aligned_alloc(4096, DESC_BUF_SIZE);
  data_mem = aligned_alloc(4096, DATA_BUF_SIZE);
  cq_mem = aligned_alloc(4096, CQ_BUF_SIZE);
  pending = calloc(cfg.io_depth, sizeof(struct pending_io));
  desc_remote_bufs = calloc(cfg.io_depth, sizeof(struct doca_buf *));
  
  if (!desc_mem || !data_mem || !cq_mem || !pending || !desc_remote_bufs) {
    printf("[DEBUG] Memory alloc FAILED\n");
    goto destroy;
  }
  memset(desc_mem, 0, DESC_BUF_SIZE);
  memset(data_mem, 0x55, DATA_BUF_SIZE);
  memset(cq_mem, 0, CQ_BUF_SIZE);
  printf("[DEBUG] Memory OK\n");
  fflush(stdout);

  /* Create mmaps */
  result = doca_mmap_create(&resources.state.src_mmap);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_add_dev(resources.state.src_mmap, resources.state.dev);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_set_memrange(resources.state.src_mmap, desc_mem, DESC_BUF_SIZE);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_set_permissions(resources.state.src_mmap, DOCA_ACCESS_FLAG_LOCAL_READ_WRITE);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_start(resources.state.src_mmap);
  if (result != DOCA_SUCCESS) goto destroy;

  result = doca_mmap_create(&data_mmap);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_add_dev(data_mmap, resources.state.dev);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_set_permissions(data_mmap,
      DOCA_ACCESS_FLAG_PCI_READ_WRITE | DOCA_ACCESS_FLAG_LOCAL_READ_WRITE);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_set_memrange(data_mmap, data_mem, DATA_BUF_SIZE);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_start(data_mmap);
  if (result != DOCA_SUCCESS) goto destroy;

  const void *data_export_desc;
  size_t data_export_len;
  result = doca_mmap_export_pci(data_mmap, resources.state.dev, &data_export_desc, &data_export_len);
  if (result != DOCA_SUCCESS) goto destroy;

  result = doca_mmap_create(&cq_mmap);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_add_dev(cq_mmap, resources.state.dev);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_set_permissions(cq_mmap,
      DOCA_ACCESS_FLAG_PCI_READ_WRITE | DOCA_ACCESS_FLAG_LOCAL_READ_WRITE);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_set_memrange(cq_mmap, cq_mem, CQ_BUF_SIZE);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_mmap_start(cq_mmap);
  if (result != DOCA_SUCCESS) goto destroy;

  const void *cq_export_desc;
  size_t cq_export_len;
  result = doca_mmap_export_pci(cq_mmap, resources.state.dev, &cq_export_desc, &cq_export_len);
  if (result != DOCA_SUCCESS) goto destroy;

  /* Connect to DPU */
  printf("[DEBUG] Connecting to DPU...\n");
  fflush(stdout);
  if (ssd_connect_to_dpu(cfg.dpu_ip, cfg.dpu_port, &sock_fd) != DOCA_SUCCESS) goto destroy;
  printf("[DEBUG] Connected\n");
  fflush(stdout);

  if (ssd_recv_config(sock_fd, &dpu_pkg) != DOCA_SUCCESS) goto destroy;

  my_pkg.addr = (uintptr_t)data_mem;
  my_pkg.len = DATA_BUF_SIZE;
  my_pkg.io_depth = cfg.io_depth;
  my_pkg.export_desc_len = data_export_len;
  memcpy(my_pkg.export_desc, data_export_desc, data_export_len);
  ssd_send_config(sock_fd, &my_pkg);

  my_pkg.addr = (uintptr_t)cq_mem;
  my_pkg.len = CQ_BUF_SIZE;
  my_pkg.export_desc_len = cq_export_len;
  memcpy(my_pkg.export_desc, cq_export_desc, cq_export_len);
  ssd_send_config(sock_fd, &my_pkg);

  result = doca_mmap_create_from_export(NULL, dpu_pkg.export_desc, dpu_pkg.export_desc_len,
                                        resources.state.dev, &desc_remote_mmap);
  if (result != DOCA_SUCCESS) goto destroy;

  result = doca_pe_connect_ctx(resources.state.pe, resources.state.ctx);
  if (result != DOCA_SUCCESS) goto destroy;
  result = doca_ctx_start(resources.state.ctx);
  if (result != DOCA_SUCCESS) goto destroy;

  /* Pre-allocate buffers */
  result = doca_buf_inventory_buf_get_by_addr(resources.state.buf_inv,
      resources.state.src_mmap, desc_mem, DESC_BUF_SIZE, &desc_local_buf);
  if (result != DOCA_SUCCESS) goto destroy;

  for (int i = 0; i < cfg.io_depth; i++) {
    uintptr_t dpu_slot_addr = dpu_pkg.addr + (i * sizeof(struct ssd_descriptor));
    result = doca_buf_inventory_buf_get_by_addr(resources.state.buf_inv,
        desc_remote_mmap, (void*)dpu_slot_addr, sizeof(struct ssd_descriptor), 
        &desc_remote_bufs[i]);
    if (result != DOCA_SUCCESS) goto destroy;
  }
  printf("[DEBUG] Buffers OK\n");
  fflush(stdout);

  struct ssd_descriptor *sq_ring = (struct ssd_descriptor *)desc_mem;
  volatile struct ssd_completion *cq_ring = (volatile struct ssd_completion *)cq_mem;

  uint64_t next_msg_id = 1;
  int in_flight = 0;
  
  time_t start_time = time(NULL);
  time_t end_time = start_time + cfg.duration;
  time_t last_stats_time = start_time;
  bool test_running = true;
  
  srand(time(NULL));

  /* Helper to submit a descriptor for a slot */
  #define SUBMIT_SLOT(slot) do { \
    int is_read = (rand() % 100) < cfg.rw_ratio; \
    sq_ring[slot].msg_id = next_msg_id; \
    sq_ring[slot].op_type = is_read ? SSD_OP_READ : SSD_OP_WRITE; \
    sq_ring[slot].data_addr = (uintptr_t)data_mem + (rand() % (DATA_BUF_SIZE - cfg.io_size)); \
    sq_ring[slot].data_len = cfg.io_size; \
    pending[slot].msg_id = next_msg_id; \
    pending[slot].in_use = true; \
    clock_gettime(CLOCK_MONOTONIC, &pending[slot].submit_time); \
    doca_buf_set_data(desc_local_buf, &sq_ring[slot], sizeof(struct ssd_descriptor)); \
    doca_buf_reset_data_len(desc_remote_bufs[slot]); \
    struct doca_dma_task_memcpy *task; \
    result = doca_dma_task_memcpy_alloc_init(resources.dma_ctx, \
        desc_local_buf, desc_remote_bufs[slot], (union doca_data){0}, &task); \
    if (result == DOCA_SUCCESS) { \
      result = doca_task_submit(doca_dma_task_memcpy_as_task(task)); \
      if (result == DOCA_SUCCESS) { \
        resources.num_remaining_tasks++; \
        next_msg_id++; \
        in_flight++; \
        if (is_read) read_ops++; else write_ops++; \
      } else { \
        doca_task_free(doca_dma_task_memcpy_as_task(task)); \
        pending[slot].in_use = false; \
      } \
    } else { \
      pending[slot].in_use = false; \
    } \
  } while(0)

  /* Initial submission - fill all slots */
  printf("[DEBUG] Submitting initial %d descriptors...\n", cfg.io_depth);
  fflush(stdout);
  for (int slot = 0; slot < cfg.io_depth && !force_quit; slot++) {
    SUBMIT_SLOT(slot);
  }
  printf("[DEBUG] Initial submission done, in_flight=%d\n", in_flight);
  fflush(stdout);

  /* Main loop - poll CQ and resubmit on completion */
  while (!force_quit && (test_running || in_flight > 0)) {
    /* Progress PE for descriptor DMAs */
    doca_pe_progress(resources.state.pe);

    /* Poll CQ - check each slot */
    for (int slot = 0; slot < cfg.io_depth && !force_quit; slot++) {
      if (!pending[slot].in_use) continue;
      if (cq_ring[slot].msg_id == 0) continue;
      
      uint64_t completed_id = cq_ring[slot].msg_id;
      
      if (pending[slot].msg_id == completed_id) {
        /* Calculate latency */
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        double latency = get_elapsed_us(&pending[slot].submit_time, &now);
        total_latency_us += latency;
        interval_latency_us += latency;
        if (latency < min_latency_us) min_latency_us = latency;
        if (latency > max_latency_us) max_latency_us = latency;

        /* Clear completion */
        cq_ring[slot].msg_id = 0;
        pending[slot].in_use = false;
        in_flight--;
        total_ops++;
        interval_ops++;

        /* Immediately resubmit if test still running */
        if (test_running && !force_quit) {
          SUBMIT_SLOT(slot);
        }
      }
    }

    /* Check if test duration expired */
    if (time(NULL) >= end_time && test_running) {
      test_running = false;
      printf("[DEBUG] Test ended, draining %d in-flight ops...\n", in_flight);
      fflush(stdout);
    }
    
    /* Timeout if no progress for 3 seconds when draining */
    static time_t drain_start = 0;
    static int last_in_flight = -1;
    if (!test_running && in_flight > 0) {
      if (drain_start == 0) drain_start = time(NULL);
      if (in_flight != last_in_flight) {
        drain_start = time(NULL);
        last_in_flight = in_flight;
      } else if (time(NULL) - drain_start > 3) {
        printf("[DEBUG] Timeout waiting for %d ops, exiting\n", in_flight);
        fflush(stdout);
        break;
      }
    }

    /* Periodic stats */
    time_t now = time(NULL);
    if (now - last_stats_time >= STATS_INTERVAL) {
      double interval_avg_lat = interval_ops > 0 ? interval_latency_us / interval_ops : 0;
      double interval_iops = (double)interval_ops / STATS_INTERVAL;
      double interval_bw = (double)(interval_ops * cfg.io_size) / (1024 * 1024) / STATS_INTERVAL;

      printf("[STATS] IOPS: %.0f, BW: %.2f MB/s, Lat: %.1f us, InFlight: %d\n",
             interval_iops, interval_bw, interval_avg_lat, in_flight);
      fflush(stdout);

      interval_ops = 0;
      interval_latency_us = 0;
      last_stats_time = now;
    }

    /* No yield - maximum throughput */
  }

  time_t elapsed = time(NULL) - start_time;
  double avg_latency = total_ops > 0 ? total_latency_us / total_ops : 0;
  uint64_t iops = elapsed > 0 ? total_ops / elapsed : total_ops;
  double throughput_mbs = (double)(total_ops * cfg.io_size) / (1024 * 1024) / (elapsed > 0 ? elapsed : 1);

  printf("\n=== Final Statistics ===\n");
  printf("Duration: %ld sec, Ops: %lu, IOPS: %lu, BW: %.2f MB/s\n",
         elapsed, total_ops, iops, throughput_mbs);
  printf("Latency (us): min=%.1f, avg=%.1f, max=%.1f\n",
         min_latency_us == DBL_MAX ? 0 : min_latency_us, avg_latency, max_latency_us);
  fflush(stdout);

destroy:
  if (desc_local_buf) doca_buf_dec_refcount(desc_local_buf, NULL);
  for (int i = 0; i < cfg.io_depth; i++) {
    if (desc_remote_bufs && desc_remote_bufs[i]) 
      doca_buf_dec_refcount(desc_remote_bufs[i], NULL);
  }
  free(desc_remote_bufs);
  free(pending);
  if (desc_remote_mmap) doca_mmap_destroy(desc_remote_mmap);
  if (cq_mmap) doca_mmap_destroy(cq_mmap);
  if (data_mmap) doca_mmap_destroy(data_mmap);
  destroy_dma_resources(&resources);
  ssd_close_socket(sock_fd);
  if (desc_mem) free(desc_mem);
  if (data_mem) free(data_mem);
  if (cq_mem) free(cq_mem);

  return 0;
}
