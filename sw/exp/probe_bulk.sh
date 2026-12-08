#!/usr/bin/env bash
# One latency point under load: a 64 B RDMA latency probe on the NIC (flow 0) while the same NIC carries bulk RDMA
# writes from the client and the SSD (flow 1) serves fio reads. All three send to the host over the upstream link;
# at high fio rates the NIC and the SSD together exceed it. Optionally programs the switch policy first.
#
#   probe_bulk.sh <name> [options]
#     --nic-exp EXP       write_lat (default) | read_lat: the probe
#     --bulk-size N       message size of the bulk RDMA writes (default 128; BULK_PROCS processes, default 8); --no-bulk for none
#     --rate MBPS         cap fio at MBPS MB/s in total (default: unlimited); --no-ssd for no fio
#     --bs B              fio block size (default 4k; random reads, depth 64, 8 jobs)
#     --iters N --reps R  probe: N iterations per run (default 500000), R runs (default 3, the median is reported)
#     --scheme N          0 RR, 2 DRR, 3 A-DRR, 4 D-DRR      (default: leave the switch as it is)
#     --flowA "Q w g" --flowB "Q w g"   quantum (DW), weight, guarantee (DW per 10 us epoch; 1 Gb/s = 312.5) of NIC / SSD
#     --hdr N             header DW charged per TLP (default 0 when a scheme is given)
# Output: $OUT_ROOT/<stamp>_<name>/ with fio.json, the perftest logs (*_bulk/, *_lat<r>/) and result.txt (one line:
# SSD throughput and NIC bulk throughput during the probe runs, probe latency in us).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; source "$HERE/env.sh"
NAME=${1:?name}; shift
NEXP=write_lat; BULK=128; SSDON=1; RATE=""; BS=4k; LAT_N=500000; REPS=3; SCHEME=""; FA=""; FB=""; HDR=""
while [ $# -gt 0 ]; do case "$1" in
  --nic-exp) NEXP=$2; shift 2;; --bulk-size) BULK=$2; shift 2;; --no-bulk) BULK=0; shift;; --no-ssd) SSDON=0; shift;;
  --rate) RATE=$2; shift 2;; --bs) BS=$2; shift 2;; --iters) LAT_N=$2; shift 2;; --reps) REPS=$2; shift 2;;
  --scheme) SCHEME=$2; shift 2;; --flowA) FA=$2; shift 2;; --flowB) FB=$2; shift 2;; --hdr) HDR=$2; shift 2;;
  *) echo "unknown option $1"; exit 1;; esac; done
FIO_CORES=${FIO_CORES:-40-49}                        # fio threads (same socket as the switch, away from the perftest cores)
PROBE_SERVER_CORE=${PROBE_SERVER_CORE:-50}; PROBE_CLIENT_CORE=${PROBE_CLIENT_CORE:-10}   # the bulk processes use CLIENT_CORES_A
BULK_T=${BULK_T:-$(( 20 + 15 * REPS ))}               # the bulk writes and fio must outlast the probe runs
STAMP=$(date +%Y%m%d_%H%M%S); OUT="$OUT_ROOT/${STAMP}_$NAME"; mkdir -p "$OUT"
run() { echo "+ $*" >> "$OUT/meta.txt"; "$@"; }
# a probe that is killed can leave its client spinning on the probe's core of the client machine, which stalls later probes
probe_clean() { pkill -x ib_write_lat; pkill -x ib_read_lat; [ "$PEER" = local ] || ssh -o BatchMode=yes "$PEER" 'pkill -u $USER -x ib_write_lat; pkill -u $USER -x ib_read_lat'; return 0; }
left=$( { pgrep -x "ib_write_lat|ib_read_lat|ib_write_bw"; [ "$PEER" = local ] || ssh -o BatchMode=yes "$PEER" 'pgrep -x "ib_write_lat|ib_read_lat|ib_write_bw"'; } | wc -l)
[ "$left" -eq 0 ] || { echo "ERROR: $left perftest processes are still running on the host or the client"; exit 1; }
SSD=""; b=""; if [ $SSDON -eq 1 ]; then SSD=${SSD_DEV:-$(ssd_of "$SSD_BDF")} || exit 1; b=$(basename "$SSD"); fi
echo "name=$NAME probe=$NEXP bulk_size=$BULK ssd=$SSDON fio=randread/$BS/qd64/j8 rate=${RATE:-max} iters=$LAT_N reps=$REPS" >> "$OUT/meta.txt"

# ---- switch policy
if [ -n "$SCHEME" ]; then
  run sudo "$TARDIS_SET" "$SW_BDF" ce "${CE_UP:-35000}" "${CE_DN:-35000}"
  run sudo "$TARDIS_SET" "$SW_BDF" qscale "${QSCALE_UP:-2048}" "${QSCALE_DN:-4096}"
  run sudo "$TARDIS_SET" "$SW_BDF" cemode "${CEMODE:-0}"
  run sudo "$TARDIS_SET" "$SW_BDF" scheme "$SCHEME"
  run sudo "$TARDIS_SET" "$SW_BDF" hdr "${HDR:-0}"
  run sudo "$TARDIS_SET" "$SW_BDF" flow $NIC_A_FLOW up ${FA:-128 1 0}
  run sudo "$TARDIS_SET" "$SW_BDF" flow $NIC_B_FLOW up ${FB:-128 1 0}
fi
sudo "$TARDIS_SET" "$SW_BDF" show >> "$OUT/meta.txt" 2>&1

# ---- load: fio on the SSD (reads only), then the bulk RDMA writes on the NIC
sectors() { local sec=0 x st; [ -n "$b" ] || { echo 0; return; }      # with NVMe multipath the kernel counts on the path device
  for st in /sys/block/$b/stat /sys/block/${b%n*}c*n${b##*n}/stat; do [ -r "$st" ] && { read -r _ _ x _ < "$st"; sec=$(( sec + x )); }; done; echo $sec; }
FIO=""; BG=""
if [ $SSDON -eq 1 ]; then
  r=""; [ -n "$RATE" ] && r="--rate=$(( RATE * 1000000 / 8 ))"
  cmd="sudo fio --name=ssd --filename=$SSD --readonly --rw=randread --bs=$BS --iodepth=64 --ioengine=libaio --direct=1 --numjobs=8 --cpus_allowed=$FIO_CORES --group_reporting=1 --time_based --runtime=$(( BULK_T + 15 )) $r --output-format=json --output=$OUT/fio.json"
  echo "+ $cmd" >> "$OUT/meta.txt"; $cmd > "$OUT/fio.log" 2>&1 & FIO=$!
  sleep 3; kill -0 $FIO 2>/dev/null || { echo "fio exited early:"; tail -5 "$OUT/fio.log"; exit 1; }
fi
if [ "$BULK" != 0 ]; then
  OUT_ROOT="$OUT" REPORT=duration INSTANCES=${BULK_PROCS:-8} "$HERE/run_pair.sh" bulk write_bw "$BULK" "$BULK" --only A --duration "$BULK_T" > "$OUT/bulk.out" 2>&1 & BG=$!
  sleep 10
else sleep 5; fi

# ---- the probe runs
s0=$(sectors); t0=$(date +%s.%N)
for rep in $(seq 1 "$REPS"); do
  OUT_ROOT="$OUT" REPORT=iters INSTANCES=1 PORT_A=18580 SERVER_CORES_A=$PROBE_SERVER_CORE CLIENT_CORES_A=$PROBE_CLIENT_CORE LAT_ITERS=$LAT_N \
    timeout 45 "$HERE/run_pair.sh" "lat$rep" "$NEXP" 64 64 --only A > "$OUT/lat$rep.out" 2>&1 || { echo "probe run $rep ended with an error or timeout" >> "$OUT/meta.txt"; probe_clean; }
done
s1=$(sectors); t1=$(date +%s.%N)
probe_clean
[ -n "$BG" ] && wait $BG; [ -n "$FIO" ] && wait $FIO
be=""; [ -n "$BG" ] && be=$(grep -h '^client_end=' "$OUT"/*_bulk/meta.txt 2>/dev/null | tail -1 | cut -d= -f2)
python3 - "$s0" "$t0" "$s1" "$t1" "${be:-0}" "$OUT" <<'PY' | tee "$OUT/result.txt"
import sys, glob, statistics as st
s0, t0, s1, t1, be, D = int(sys.argv[1]), float(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4]), float(sys.argv[5]), sys.argv[6]
bulk = 0.0                                             # sum of the per-process averages of the bulk writes (Gb/s)
for f in glob.glob(D + "/*_bulk/A.client.log"):
    for l in open(f, errors="replace"):
        p = l.split()
        if len(p) >= 5 and p[0].isdigit() and p[1].isdigit():
            try: bulk += float(p[3])
            except ValueError: pass
L = []                                                 # per probe run: typical, average, p99, p99.9 (us)
for f in sorted(glob.glob(D + "/*_lat*/A.client.log")):
    for l in open(f, errors="replace"):
        p = l.split()
        if len(p) >= 9 and p[0] == "64" and p[1].isdigit(): L.append([float(p[i]) for i in (4, 5, 7, 8)])
out = "ssd_gbps=%.3f nic_bulk_gbps=%.3f" % ((s1 - s0) * 512 * 8 / (t1 - t0) / 1e9, bulk)
if L:
    m = [st.median(x[i] for x in L) for i in range(4)]
    out += " lat_p50=%.3f lat_avg=%.3f lat_p99=%.3f lat_p999=%.3f lat_reps=%d" % (m[0], m[1], m[2], m[3], len(L))
if be and t1 > be - 2: out += " WARNING=probe_outlasted_the_bulk_writes"
print(out)
PY
