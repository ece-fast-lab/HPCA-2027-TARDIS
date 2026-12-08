#!/usr/bin/env bash
# One SSD + NIC co-run behind the switch: the SSD (flow 1) serves fio reads, the NIC (flow 0) serves perftest from the
# client, both sending data to the host over the upstream link. Optionally programs the switch policy first.
#
#   ssd_nic.sh <name> [options]
#     --nic-exp EXP       write_bw (default) | read_bw | write_lat | read_lat
#     --nic-size N        RDMA message size in bytes (default 512; messages above 512 B are split into 512 B TLPs)
#     --no-nic / --no-ssd run one device alone
#     --bf2               use the BlueField-2 port instead of the NIC behind the switch (implies --no-ssd, no policy)
#     --duration S        measurement window of a throughput run (default 20)
#     --iters N --reps R  latency runs: N iterations per run (default 500000), R runs (default 3, the median is reported);
#                         fio runs for LAT_WINDOW seconds (default 15 R + 10) around them
#     --bs B --rw MODE --iodepth D --numjobs J     fio workload (default 64k randread, depth 64, 8 jobs)
#     --rate MBPS         cap fio at MBPS MB/s in total (default: unlimited)
#     --scheme N          0 RR, 2 DRR, 3 A-DRR, 4 D-DRR      (default: leave the switch as it is)
#     --flowA "Q w g" --flowB "Q w g"   quantum (DW), weight, guarantee (DW per 10 us epoch; 1 Gb/s = 312.5) of NIC / SSD
#     --hdr N             header DW charged per TLP (default 0 when a scheme is given: shares are payload shares)
#     --dry-run
# Output: $OUT_ROOT/<stamp>_<name>/ with fio.json, the perftest logs (nic*/), counters.csv (switch counters every 0.5 s)
# and result.txt (one line: NIC and SSD throughput from the tools and from the switch counters, NIC latency).
# Throughput runs: fio measures for --duration seconds after a 6 s ramp; perftest runs over the same window.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; source "$HERE/env.sh"
NAME=${1:?name}; shift
NEXP=write_bw; NSIZE=512; DUR=20; NIC=1; SSDON=1; BF2=0; ITERS_L=500000; REPS=3; BS=64k; RW=randread; IOD=64; NJ=8; RATE=""
SCHEME=""; FA=""; FB=""; HDR=""; DRY=0
while [ $# -gt 0 ]; do case "$1" in
  --nic-exp) NEXP=$2; shift 2;; --nic-size) NSIZE=$2; shift 2;; --no-nic) NIC=0; shift;; --no-ssd) SSDON=0; shift;; --bf2) BF2=1; SSDON=0; shift;;
  --duration) DUR=$2; shift 2;; --iters) ITERS_L=$2; shift 2;; --reps) REPS=$2; shift 2;;
  --bs) BS=$2; shift 2;; --rw) RW=$2; shift 2;; --iodepth) IOD=$2; shift 2;; --numjobs) NJ=$2; shift 2;; --rate) RATE=$2; shift 2;;
  --scheme) SCHEME=$2; shift 2;; --flowA) FA=$2; shift 2;; --flowB) FB=$2; shift 2;; --hdr) HDR=$2; shift 2;;
  --dry-run) DRY=1; shift;; *) echo "unknown option $1"; exit 1;; esac; done
case "$NEXP" in *_lat) LAT=1;; *) LAT=0;; esac
FIO_CORES=${FIO_CORES:-40-49}                        # fio threads (same socket as the switch, away from the perftest cores)
STAMP=$(date +%Y%m%d_%H%M%S); OUT="$OUT_ROOT/${STAMP}_$NAME"; mkdir -p "$OUT"
run() { echo "+ $*" | tee -a "$OUT/meta.txt"; [ $DRY -eq 1 ] || "$@"; }
SSD=""; if [ $SSDON -eq 1 ]; then SSD=${SSD_DEV:-$(ssd_of "$SSD_BDF")} || { [ $DRY -eq 1 ] && SSD=/dev/nvmeXn1 || exit 1; }; fi
echo "name=$NAME nic=$NIC ssd=$SSDON bf2=$BF2 nic_exp=$NEXP nic_size=$NSIZE duration=$DUR fio=$RW/$BS/qd$IOD/j$NJ rate=${RATE:-max} ssd_dev=$SSD" >> "$OUT/meta.txt"

# ---- switch policy
if [ -n "$SCHEME" ] && [ $BF2 -eq 0 ]; then
  run sudo "$TARDIS_SET" "$SW_BDF" ce "${CE_UP:-35000}" "${CE_DN:-35000}"          # Gen4 x8 capacity in DW per epoch (D-DRR)
  run sudo "$TARDIS_SET" "$SW_BDF" qscale "${QSCALE_UP:-2048}" "${QSCALE_DN:-4096}" # A-DRR quanta scale
  run sudo "$TARDIS_SET" "$SW_BDF" cemode "${CEMODE:-0}"
  run sudo "$TARDIS_SET" "$SW_BDF" scheme "$SCHEME"
  run sudo "$TARDIS_SET" "$SW_BDF" hdr "${HDR:-0}"
  run sudo "$TARDIS_SET" "$SW_BDF" flow $NIC_A_FLOW up ${FA:-128 1 0}
  run sudo "$TARDIS_SET" "$SW_BDF" flow $NIC_B_FLOW up ${FB:-128 1 0}
fi
[ $DRY -eq 1 ] || [ $BF2 -eq 1 ] || sudo "$TARDIS_SET" "$SW_BDF" show >> "$OUT/meta.txt" 2>&1

# ---- fio on the SSD (reads only)
FIO=""
start_fio() { # $1 runtime_s  $2 ramp_s
  local r=""; [ -n "$RATE" ] && r="--rate=$(python3 -c "print(int($RATE*1000000/$NJ))")"
  local cmd="sudo fio --name=ssd --filename=$SSD --readonly --rw=$RW --bs=$BS --iodepth=$IOD --ioengine=libaio --direct=1 --numjobs=$NJ --cpus_allowed=$FIO_CORES --group_reporting=1 --time_based --runtime=$1 --ramp_time=$2 $r --output-format=json --output=$OUT/fio.json"
  echo "+ $cmd" | tee -a "$OUT/meta.txt"; [ $DRY -eq 1 ] && return 0
  $cmd > "$OUT/fio.log" 2>&1 & FIO=$!
  sleep 1; kill -0 $FIO 2>/dev/null || { echo "fio exited early:"; tail -5 "$OUT/fio.log"; exit 1; }
}
SAMPLER=""
start_sampler() { [ $DRY -eq 1 ] || [ $BF2 -eq 1 ] || { AVG=${SAMPLE_AVG:-16} "$HERE/sample_counters.sh" "$OUT/counters.csv" 0.5 0 > /dev/null 2>&1 & SAMPLER=$!; }; }
stop_sampler()  { [ -n "$SAMPLER" ] && { kill $SAMPLER 2>/dev/null; wait $SAMPLER 2>/dev/null; }; return 0; }
nic_run() { # $1 tag  $2.. extra run_pair options; environment selects the device
  local tag=$1; shift; local d=()
  [ $DRY -eq 1 ] && d=(--dry-run)
  if [ $BF2 -eq 1 ]; then
    # the BlueField-2 sits on socket 0: its perftest processes run there, not on the switch's socket
    local sc=$BF2_SERVER_CORES; [ $LAT -eq 1 ] && sc=$BF2_LAT_SERVER_CORE
    OUT_ROOT="$OUT/nic" NIC_A_BDF="$BF2_BDF" NIC_A_IP="$BF2_IP" PEER_NET_A="$PEER_NET_BF2" SERVER_CORES_A="$sc" "$HERE/run_pair.sh" "$tag" "$NEXP" "$NSIZE" "$NSIZE" --only A "$@" "${d[@]}"
  else
    OUT_ROOT="$OUT/nic" "$HERE/run_pair.sh" "$tag" "$NEXP" "$NSIZE" "$NSIZE" --only A "$@" "${d[@]}"
  fi 2>&1 | grep -E "^(latency|steady state|ERROR)" | tee -a "$OUT/meta.txt"
}

DISK=""
start_disk() { # sectors read by the SSD every 0.25 s (kernel block statistics): SSD throughput over any window
  [ $DRY -eq 1 ] && return 0; local b; b=$(basename "$SSD")
  # with NVMe multipath the kernel counts on the path device (nvme0c0n1), not on the namespace head (nvme0n1): add them up
  ( echo "t,sectors"; while :; do sec=0; for st in /sys/block/$b/stat /sys/block/${b%n*}c*n${b##*n}/stat; do [ -r "$st" ] && { read -r _ _ x _ < "$st"; sec=$(( sec + x )); }; done
      echo "$(date +%s.%N),$sec"; sleep 0.25; done ) > "$OUT/disk.csv" & DISK=$!
}
stop_disk() { [ -n "$DISK" ] && { kill $DISK 2>/dev/null; wait $DISK 2>/dev/null; }; return 0; }

if [ $LAT -eq 0 ]; then                                    # ---- throughput run
  if [ $NIC -eq 1 ] && [ $SSDON -eq 1 ]; then
    # fio runs first and outlasts the NIC run. perftest reports the NIC over its run without the first and last 2 s
    # (its default margin); the SSD and the switch counters are evaluated over the same window (window.txt).
    start_fio $(( DUR + ${FIO_LEAD:-20} )) 0; start_disk; start_sampler
    REPORT=duration nic_run bw --duration "$DUR"
    if [ $DRY -eq 0 ]; then
      [ -d /proc/$FIO ] || echo "WARNING: fio ended before the NIC run was collected; raise FIO_LEAD" | tee -a "$OUT/meta.txt"
      ce=$(grep -h '^client_end=' "$OUT"/nic/*_bw/meta.txt 2>/dev/null | tail -1 | cut -d= -f2)
      [ -n "$ce" ] && python3 -c "print($ce - $DUR + 2, $ce - 2)" > "$OUT/window.txt"
    fi
    stop_disk; stop_sampler; [ -n "$FIO" ] && wait $FIO
  else
    [ $SSDON -eq 1 ] && start_fio "$DUR" 3
    start_sampler
    if [ $NIC -eq 1 ]; then REPORT=duration nic_run bw --duration "$DUR"
    elif [ $DRY -eq 0 ]; then sleep $(( DUR + 3 )); fi
    [ -n "$FIO" ] && wait $FIO
    stop_sampler
  fi
else                                                       # ---- latency runs under a steady fio load
  LATW=${LAT_WINDOW:-$(( REPS * 15 + 10 ))}                 # fio runs for this long; the latency runs must fit inside
  [ $SSDON -eq 1 ] && { start_fio "$LATW" 0; [ $DRY -eq 1 ] || sleep 8; }
  start_sampler
  for r in $(seq 1 "$REPS"); do INSTANCES=1 LAT_ITERS=$ITERS_L SERVER_CORES_A=${LAT_SERVER_CORE:-50} nic_run "lat$r"; [ $DRY -eq 1 ] || sleep 1; done
  stop_sampler
  if [ -n "$FIO" ]; then
    pgrep -x fio > /dev/null || echo "WARNING: fio ended before the latency runs did; raise LAT_WINDOW (now $LATW s)" | tee -a "$OUT/meta.txt"
    wait $FIO 2>/dev/null
  fi
fi
[ $DRY -eq 1 ] && exit 0
python3 "$HERE/summarize.py" "$OUT" | tee "$OUT/result.txt"
