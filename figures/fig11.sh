#!/usr/bin/env bash
# Figure 11: latency of a 64 B RDMA probe (writes, then reads) on a NIC that also carries bulk RDMA writes (5 processes,
# 128 B messages, 41 Gb/s: less than half of what the upstream link carries), against the achieved throughput of
# co-located fio 4 KB random reads on the SSD (8 jobs, queue depth 64, rate-limited), under RR, DRR and D-DRR with a
# 44 Gb/s guarantee for the NIC. Each point: 3 probe runs of 500000 iterations, median of avg / p99 / p99.9, and the
# throughput of the bulk writes and of the SSD during the probe runs. The figure draws avg and p99.
#   figures/fig11.sh --recorded | --live     (--live: about one hour)
# Output: out/fig11.pdf and the plotted values.
FIG=fig11; source "$(dirname "$0")/hw_common.sh"
if [ "$MODE" = "--live" ]; then
  BULK=${BULK:-128}; export BULK_PROCS=${BULK_PROCS:-5}  # bulk writes: message size and processes
  G_NIC=${G_NIC:-13750}                                  # NIC guarantee in DW per 10 us epoch: 44 Gb/s x 312.5
  # pt <exp> <case> <bulk size, 0 = none> <fio rate in MB/s | 0 = no fio | max>
  pt() {
    local e=$1 c=$2 bulk=$3 r=$4 p o line n
    case $c in rr) p=(--scheme 0);; drr) p=(--scheme 2);; ddrr) p=(--scheme 4 --flowA "128 1 $G_NIC");; esac
    case $r in 0) o=(--no-ssd);; max) o=();; *) o=(--rate "$r");; esac
    [ "$bulk" = 0 ] && o+=(--no-bulk) || o+=(--bulk-size "$bulk")
    for n in 1 2; do                                     # a point without a latency result is repeated once
      line=$(OUT_ROOT="$ROOT/$D/runs" sw/exp/probe_bulk.sh "${e}_${c}_bulk${bulk}_rate$r" --nic-exp "$e" "${o[@]}" "${p[@]}" 9<&- | tail -1)
      case "$line" in *lat_p50=*) break;; esac
      echo "  no latency result for [$e $c bulk=$bulk rate=$r], retrying"; sleep 5
    done
    echo "exp=$e case=$c bulk=$bulk rate=$r $line" | tee -a "$D/results.txt"
  }
  for e in ${EXPS:-write_lat read_lat}; do
    pt "$e" rr 0 0                                       # reference: the probe alone
    pt "$e" rr "$BULK" 0                                 # bulk writes on the NIC, SSD idle: the common first point
    for r in ${RATES:-1200 2400 3600 4500 5200 6000 max}; do
      for c in ${CASES:-rr drr ddrr}; do pt "$e" "$c" "$BULK" "$r"; done
    done
  done
fi
python3 figures/plot_hw.py fig11 "$D" out/fig11.pdf
