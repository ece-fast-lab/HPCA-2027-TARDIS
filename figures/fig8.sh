#!/usr/bin/env bash
# Figure 8 (and Figure 5(b), its RR subset): SSD and NIC throughput alone and together, by RDMA message size, under
# TLP-wise RR, DRR and A-DRR. SSD: fio 64 KB random reads; NIC: RDMA writes from the client; both send to the host.
#   figures/fig8.sh --recorded | --live      (--live: about 25 minutes)
# BF2 bars: the BlueField-2 baseline, whose embedded switch carries an SSD-like DOCA-DMA flow (64 KB transfers at depth 2 from its
# Arm cores to host memory) next to its own NIC (sw/exp/bf2_dma.sh). --live runs them when the BlueField-2 can be
# reached over ssh (BF2_DPU in sw/exp/env.sh) and skips them otherwise; BF2=0 skips them.
# Output: out/fig8.pdf and a table with the deviation from the fair-share reference min(solo throughput, capacity / 2).
FIG=${FIG:-fig8}; source "$(dirname "$0")/hw_common.sh"
if [ "$MODE" = "--live" ]; then
  T=${DUR:-15}
  ts scheme 0
  point "case=ssd_only" --no-nic --duration "$T"
  for s in ${SIZES:-64 128 256 512 1024}; do
    point "case=nic_only size=$s" --no-ssd --nic-size "$s" --duration "$T"
    for c in ${CASES:-rr drr adrr}; do
      case $c in rr) p=(--scheme 0);; drr) p=(--scheme 2);; adrr) p=(--scheme 3);; *) echo "unknown case $c"; exit 1;; esac
      point "case=$c size=$s" --nic-size "$s" --duration "$T" "${p[@]}" --flowA "128 1 0" --flowB "128 1 0"
    done
  done
  if [ "${BF2:-1}" = 1 ] && sw/exp/bf2_dma.sh --check; then  # BlueField-2: DOCA-DMA alone, its NIC alone, both together
    bpt() { local tags=$1; shift; echo "$tags $(OUT_ROOT="$ROOT/$D/runs" sw/exp/bf2_dma.sh "$(echo "$tags" | tr ' =' '__')" "$@" 9<&- | tail -1)" | tee -a "$D/bf2.txt"; }
    bpt "case=bf2_dma_only" --no-nic --duration "$T"
    for s in ${SIZES:-64 128 256 512 1024}; do
      bpt "case=bf2_nic_only size=$s" --no-dma --nic-size "$s" --duration "$T"
      bpt "case=bf2 size=$s" --nic-size "$s" --duration "$T"
    done
  else echo "BlueField-2 runs skipped: the figure has no BF2 bars"; fi
fi
python3 figures/plot_hw.py fig8 "$D" "out/$FIG.pdf"
