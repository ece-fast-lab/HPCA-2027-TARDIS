#!/usr/bin/env bash
# Figure 9: (a) weighted partition with A-DRR: programmed NIC:SSD ratio against the measured one;
#           (b) minimum guarantees with D-DRR: NIC 72 Gb/s and SSD 32 Gb/s while the fio rate limit is swept.
# NIC: RDMA writes with 4096 B messages; SSD: fio 64 KB random reads.
#   figures/fig9.sh --recorded | --live      (--live: about 8 minutes)
# Output: out/fig9.pdf and the plotted values.
FIG=fig9; source "$(dirname "$0")/hw_common.sh"
if [ "$MODE" = "--live" ]; then
  T=${DUR:-15}
  for w in ${RATIOS:-1 2 3 4 8}; do
    point "part=a ratio=$w" --nic-size 4096 --duration "$T" --scheme 3 --flowA "$(( 128 * w )) $w 0" --flowB "128 1 0"
  done
  GN=${G_NIC:-22500}; GS=${G_SSD:-10000}                      # guarantees in DW per 10 us epoch: 72 and 32 Gb/s
  for g in ${RATES:-0 8 16 24 32 40 48 56}; do                # fio rate limit in Gb/s
    if [ "$g" = 0 ]; then o=(--no-ssd); else o=(--rate $(( g * 125 ))); fi
    point "part=b rate=$g g_nic=$GN g_ssd=$GS" --nic-size 4096 --duration "$T" "${o[@]}" --scheme 4 --flowA "128 1 $GN" --flowB "128 1 $GS"
  done
fi
python3 figures/plot_hw.py fig9 "$D" out/fig9.pdf
