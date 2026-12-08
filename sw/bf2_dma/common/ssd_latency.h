/*
 * SSD Latency Simulation
 */

#ifndef SSD_LATENCY_H_
#define SSD_LATENCY_H_

#include <stdint.h>
#include <time.h>

/* SSD Operation Types */
#define SSD_OP_READ  0
#define SSD_OP_WRITE 1

/* Latency Configuration */
struct ssd_latency_config {
    uint64_t read_latency_ns;   /* Base read latency in nanoseconds */
    uint64_t write_latency_ns;  /* Base write latency in nanoseconds */
};

/* Default latencies (typical NVMe SSD) */
#define DEFAULT_READ_LATENCY_NS   10000   /* 10 microseconds */
#define DEFAULT_WRITE_LATENCY_NS  20000   /* 20 microseconds */

/* Apply SSD latency based on operation type */
static inline void ssd_apply_latency(struct ssd_latency_config *config, uint32_t op_type) {
    struct timespec ts;
    uint64_t latency_ns;
    
    if (op_type == SSD_OP_READ) {
        latency_ns = config->read_latency_ns;
    } else {
        latency_ns = config->write_latency_ns;
    }
    
    if (latency_ns > 0) {
        ts.tv_sec = latency_ns / 1000000000ULL;
        ts.tv_nsec = latency_ns % 1000000000ULL;
        nanosleep(&ts, NULL);
    }
}

/* Initialize with default latencies */
static inline void ssd_latency_init_default(struct ssd_latency_config *config) {
    config->read_latency_ns = DEFAULT_READ_LATENCY_NS;
    config->write_latency_ns = DEFAULT_WRITE_LATENCY_NS;
}

#endif /* SSD_LATENCY_H_ */
