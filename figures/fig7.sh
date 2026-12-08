#!/usr/bin/env bash
# Figure 7: RDMA through TARDIS with TLP-wise round robin against the BlueField-2 embedded switch.
#   (a) RDMA write goodput by message size (8 processes)   (b) RDMA read latency by message size (p50, p99)
#   figures/fig7.sh --recorded | --live      (--live: about 8 minutes)
# Output: out/fig7.pdf and the plotted values.
FIG=fig7; source "$(dirname "$0")/hw_common.sh"
if [ "$MODE" = "--live" ]; then
  ts scheme 0                                                 # TARDIS: TLP-wise RR
  for dev in bf2 tardis; do
    o=(); [ $dev = bf2 ] && o=(--bf2)
    for s in ${SIZES:-48 64 112 128 240 256 496 512 1008 1024}; do
      point "part=bw dev=$dev size=$s" --no-ssd "${o[@]}" --nic-exp write_bw --nic-size "$s" --duration "${DUR:-10}"
    done
    # all message sizes in one perftest run (-a); the per-size rows are read from the client log
    PERF_EXTRA="--disable_pcie_relaxed -a" point "part=lat dev=$dev" --no-ssd "${o[@]}" --nic-exp read_lat --nic-size 64 --reps 1 --iters 20000
    cp "$(ls -d "$D"/runs/*part_lat_dev_$dev | tail -1)"/nic/*/A.client.log "$D/lat_$dev.log"
  done
fi
python3 figures/plot_hw.py fig7 "$D" out/fig7.pdf
