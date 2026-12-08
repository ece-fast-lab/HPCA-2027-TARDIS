#!/usr/bin/env bash
# Time-resolved experiment: NIC A saturates for the whole run; NIC B's demand changes in
# stages; the switch policy can change at given times. The switch counters are sampled every 0.5 s (counters.csv) and
# summarised per stage (mean shares, convergence time, live quanta, stall).
#
#   dynamic.sh <name> [options]
#     --exp write_bw            perftest tool (default write_bw; sizes via --sizeA/--sizeB, default 512)
#     --stages "full:20,low:20,full:20,off:10,full:20"
#                               NIC B demand per stage: full = INSTANCES processes; low = INSTANCES_LOW processes
#                               (default 2) or, with --low-rate G, full instances paced to G Gb/s (perftest SW rate limit);
#                               off = NIC B idle; s<N> = full instances with message size N (e.g. s128:20: B switches to
#                               128 B messages — the TLP-size change that separates payload-adaptive A-DRR from static DRR)
#     --low-rate G              use NIC-side pacing for the 'low' stages instead of fewer processes
#     --scheme N / --flowA "Q w g" / --flowB "Q w g" / --hdr N   initial switch policy (same syntax as run_pair.sh)
#     --at T "<tardis_set args>"  policy change T seconds after start (repeatable), e.g. --at 60 "flow 1 up 384 3"
#     --cmd T "<shell command>"   any command T seconds after start (repeatable), e.g. a link retrain to Gen3:
#                               --cmd 45 "$(sw/link.sh --cmd 3)"
#                               (capacity-change experiment: D-DRR with static C_e vs measured C_e, `cemode 1`)
#     --ssd-b                   the competing flow on DSP0 (flow 1) is the SSD instead of NIC B: one fio read job on the raw
#                               device (read only; bs --ssd-bs, default 128k; queue depth --ssd-iodepth, default 32) for the
#                               whole run (the stages only set the total duration). SSD + NIC version of the capacity-change
#                               figure: --ssd-b --stages full:90 --cmd 45 "<retrain>" [--at 55 "ce 18400 18400"]
#     --ssd DEV                 SSD block device (default: the nvme behind SSD_BDF, default NIC_B_BDF = 0000:9a:00.0)
#     --dry-run
#   SAMPLE_AVG=N (env, default 16): payload snapshots averaged per counter sample (see sample_counters.sh)
# Output: $OUT_ROOT/<stamp>_dyn_<name>/{A.log,B.stage<k>.log|B.fio.json,*.client.log,counters.csv,meta.txt}
# Run on the host; the client machine is driven over ssh as in run_pair.sh.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; source "$HERE/env.sh"
NAME=${1:?name}; shift
EXP=write_bw; SA=512; SB=512; STAGES="full:20,low:20,full:20"; LOWRATE=""; SCHEME=""; FA=""; FB=""; HDR=""; DRY=0; ATS=(); CMDS=()
SSD_B=0; SSD=${SSD_DEV:-}; SSD_BS=128k; SSD_IOD=32
while [ $# -gt 0 ]; do case "$1" in
  --exp) EXP=$2; shift 2;; --sizeA) SA=$2; shift 2;; --sizeB) SB=$2; shift 2;; --stages) STAGES=$2; shift 2;; --low-rate) LOWRATE=$2; shift 2;;
  --scheme) SCHEME=$2; shift 2;; --flowA) FA=$2; shift 2;; --flowB) FB=$2; shift 2;; --hdr) HDR=$2; shift 2;;
  --at) ATS+=("$2" "$3"); shift 3;; --cmd) CMDS+=("$2" "$3"); shift 3;;
  --ssd-b) SSD_B=1; shift;; --ssd) SSD=$2; shift 2;; --ssd-bs) SSD_BS=$2; shift 2;; --ssd-iodepth) SSD_IOD=$2; shift 2;;
  --dry-run) DRY=1; shift;; *) echo "unknown option $1"; exit 1;; esac; done
INSTANCES_LOW=${INSTANCES_LOW:-2}
DEV_A=$(ibdev_of "$NIC_A_BDF") || { [ $DRY -eq 1 ] && DEV_A=mlx5_A || exit 1; }
if [ $SSD_B -eq 0 ]; then DEV_B=$(ibdev_of "$NIC_B_BDF") || { [ $DRY -eq 1 ] && DEV_B=mlx5_B || exit 1; }
else                                                   # SSD behind DSP0: controller nvmeX whose PCI device is SSD_BDF, namespace /dev/nvmeXn1
  SSD_BDF=${SSD_BDF:-$NIC_B_BDF}; DEV_B="ssd"
  if [ -z "$SSD" ]; then for c in /sys/class/nvme/nvme*; do
    [ "$(basename "$(readlink -f "$c/device" 2>/dev/null)")" = "$SSD_BDF" ] || continue
    n=$(basename "$c"); for ns in /dev/${n}n1 /dev/${n}n*; do [ -b "$ns" ] && { SSD=$ns; break; }; done
    [ -z "$SSD" ] && for ns in /sys/class/nvme-subsystem/*/${n}n1 /sys/class/nvme-subsystem/*/nvme*n1; do [ -e "$ns" ] && [ -b "/dev/$(basename "$ns")" ] && { SSD=/dev/$(basename "$ns"); break; }; done
  done; fi
  [ -z "$SSD" ] && { echo "no nvme block device behind $SSD_BDF: pass --ssd /dev/nvmeXn1"; [ $DRY -eq 1 ] && SSD=/dev/nvmeX || exit 1; }
  [ $DRY -eq 0 ] && [ ! -b "$SSD" ] && { echo "$SSD is not a block device"; exit 1; }
  command -v fio >/dev/null || { echo "fio not installed"; [ $DRY -eq 1 ] || exit 1; }
fi
STAMP=$(date +%Y%m%d_%H%M%S); OUT="$OUT_ROOT/${STAMP}_dyn_$NAME"; mkdir -p "$OUT"
run() { echo "+ $*" | tee -a "$OUT/meta.txt"; [ $DRY -eq 1 ] || "$@"; }
SRV="$LAUNCH_DIR/run_rdma_server.py"; EXTRA="--report_gbits${PERF_EXTRA:+ $PERF_EXTRA}"; [ "$QPS" -gt 1 ] && EXTRA="$EXTRA -q $QPS"
peer_dev() { echo "\$(ls /sys/class/net/$1/device/infiniband)"; }
TOTAL=0; for st in ${STAGES//,/ }; do TOTAL=$(( TOTAL + ${st#*:} )); done
{ echo "name=$NAME exp=$EXP sizeA=$SA sizeB=$SB stages=$STAGES low_rate=$LOWRATE total=$TOTAL instances=$INSTANCES instances_low=$INSTANCES_LOW map=v$MAP_VERSION"; echo "devA=$DEV_A devB=$DEV_B"
  [ $SSD_B -eq 1 ] && echo "ssd=$SSD bs=$SSD_BS iodepth=$SSD_IOD (flow 1 = SSD reads for the whole run)"; } >> "$OUT/meta.txt"

# ---- initial policy (capacity registers always, so A-DRR/D-DRR see the real link: CE_UP/CE_DN default 18400 = Gen3 x8)
run sudo "$TARDIS_SET" "$SW_BDF" ce "${CE_UP:-18400}" "${CE_DN:-18400}"
run sudo "$TARDIS_SET" "$SW_BDF" qscale "${QSCALE_UP:-2048}" "${QSCALE_DN:-4096}"
[ -n "$SCHEME" ] && run sudo "$TARDIS_SET" "$SW_BDF" scheme "$SCHEME"
[ -n "$HDR" ]    && run sudo "$TARDIS_SET" "$SW_BDF" hdr "$HDR"
[ -n "$FA" ]     && run sudo "$TARDIS_SET" "$SW_BDF" flow $NIC_A_FLOW up $FA
[ -n "$FB" ]     && run sudo "$TARDIS_SET" "$SW_BDF" flow $NIC_B_FLOW up $FB
[ $DRY -eq 1 ] || sudo "$TARDIS_SET" "$SW_BDF" show >> "$OUT/meta.txt"

# clients run with -D <seconds> (duration mode: one summary row, compatible with perftest's rate limiter, which refuses
# --run_infinitely); servers are plain and exit with their client. The switch counters are the time series.
srv() { # $1 dev $2 size $3 cores $4 port $5 inst $6 log
  echo "+ python3 $SRV --exp $EXP --start-port $4 -i $5 --ib-dev $1 --gid-idx $GID_IDX --cores $3 -s $2 --extra='$EXTRA'" | tee -a "$OUT/meta.txt"
  [ $DRY -eq 1 ] || python3 "$SRV" --exp "$EXP" --start-port "$4" -i "$5" --ib-dev "$1" --gid-idx "$GID_IDX" --cores "$3" -s "$2" --extra="$EXTRA" > "$6" 2>&1 &
}
cli() { # $1 peer-netdev $2 host-ip $3 size $4 cores $5 port $6 inst $7 seconds $8 extra $9 log   (blocks for $7 s)
  local c="timeout $(( $7 + 10 )) python3 $PEER_LAUNCH_DIR/run_rdma_client.py --exp $EXP --hosts $2 --start-port $5 -i $6 --ib-dev $(peer_dev $1) --gid-idx $PEER_GID_IDX --cores $4 -s $3 -D $7 --extra='$8'"
  echo "+ ssh $PEER $c" | tee -a "$OUT/meta.txt"
  [ $DRY -eq 1 ] && { sleep 0.2; return 0; }
  if [ "$PEER" = local ]; then bash -c "$c" > "$9" 2>&1; else ssh -n "$PEER" "$c" > "$9" 2>&1; fi
}
kill_b() { [ $DRY -eq 1 ] || { pkill -f "run_rdma_server.py --exp $EXP --start-port $PORT_B" 2>/dev/null; pkill -f "ib_${EXP%_*}_${EXP#*_} -F -p $(( PORT_B ))" 2>/dev/null; for kk in $(seq 1 15); do pkill -f "ib_${EXP%_*}_${EXP#*_} -F -p $(( PORT_B + kk ))" 2>/dev/null; done; }; return 0; }

# ---- NIC A: whole run; sampler; scheduled policy changes
srv "$DEV_A" "$SA" "$SERVER_CORES_A" $PORT_A "$INSTANCES" "$OUT/A.log"; sleep 2
[ $DRY -eq 1 ] || { AVG=${SAMPLE_AVG:-16} "$HERE/sample_counters.sh" "$OUT/counters.csv" 0.5 0 > /dev/null 2>&1 & SAMPLER=$!; }   # 16 epochs per point
T0=$(date +%s.%N)                                          # fractional: the sampler's clock is fractional too, whole seconds put events up to 1 s early
el() { awk -v a="$(date +%s.%N)" -v b="$T0" 'BEGIN{printf "%.2f", a-b}'; }          # elapsed s
el_lt() { awk -v a="$(date +%s.%N)" -v b="$T0" -v c="$1" 'BEGIN{exit !(a-b<c)}'; }   # true while elapsed < $1
cli "$PEER_NET_A" "$NIC_A_IP" "$SA" "$CLIENT_CORES_A" $PORT_A "$INSTANCES" $(( TOTAL + 2 )) "$EXTRA" "$OUT/A.client.log" & PA=$!
if [ ${#ATS[@]} -gt 0 ]; then
  ( i=0; while [ $i -lt ${#ATS[@]} ]; do at=${ATS[$i]}; args=${ATS[$((i+1))]}; i=$((i+2))
      while el_lt "$at"; do sleep 0.05; done
      echo "[t=$at s ($(el))] tardis_set $args" | tee -a "$OUT/meta.txt"; [ $DRY -eq 1 ] || sudo "$TARDIS_SET" "$SW_BDF" $args >> "$OUT/meta.txt" 2>&1; done ) & PCH=$!
fi
if [ ${#CMDS[@]} -gt 0 ]; then
  ( i=0; while [ $i -lt ${#CMDS[@]} ]; do at=${CMDS[$i]}; c=${CMDS[$((i+1))]}; i=$((i+2))
      while el_lt "$at"; do sleep 0.05; done
      echo "[t=$at s ($(el))] cmd: $c" | tee -a "$OUT/meta.txt"; [ $DRY -eq 1 ] || bash -c "$c" >> "$OUT/meta.txt" 2>&1; done ) & PCM=$!
fi
# ---- NIC B: stages (each stage ends at its planned time: the client's timeout is the time left in the stage)
k=0; BOUNDS=""; elapsed=0
stage_run() { # $1 instances $2 extra $3 stage-end (s after T0) $4 k $5 message size
  srv "$DEV_B" "$5" "$SERVER_CORES_B" $PORT_B "$1" "$OUT/B.stage$4.log"; sleep 1.5
  local e=$(el); local left=$(( $3 - ${e%.*} )); [ $left -lt 1 ] && left=1
  cli "$PEER_NET_B" "$NIC_B_IP" "$5" "$CLIENT_CORES_B" $PORT_B "$1" "$left" "$2" "$OUT/B.stage$4.client.log"; kill_b
}
if [ $SSD_B -eq 1 ]; then                                  # SSD as flow 1: one steady fio read for the whole run (stages = total only)
  FIO_CMD="sudo fio --name=ssdB --filename=$SSD --rw=read --bs=$SSD_BS --iodepth=$SSD_IOD --ioengine=libaio --direct=1 --numjobs=1 --time_based --runtime=$(( TOTAL + 2 )) --output-format=json --output=$OUT/B.fio.json"
  echo "+ $FIO_CMD" | tee -a "$OUT/meta.txt"
  [ $DRY -eq 1 ] || { $FIO_CMD > "$OUT/B.fio.log" 2>&1; [ -s "$OUT/B.fio.json" ] || { echo "fio failed:"; tail -5 "$OUT/B.fio.log"; }; }
  STAGES="full:$TOTAL"
fi
for st in ${STAGES//,/ }; do
  kind=${st%%:*}; secs=${st#*:}; k=$((k+1)); end=$(( elapsed + secs ))
  [ $SSD_B -eq 1 ] && { elapsed=$end; BOUNDS="$BOUNDS${BOUNDS:+,}$elapsed"; continue; }
  echo "[t=$(el) s] stage $k: B $kind for $secs s" | tee -a "$OUT/meta.txt"
  case "$kind" in
    full) stage_run "$INSTANCES" "$EXTRA" "$end" "$k" "$SB";;
    s[0-9]*) stage_run "$INSTANCES" "$EXTRA" "$end" "$k" "${kind#s}";;
    low)  if [ -n "$LOWRATE" ]; then ni=$INSTANCES; ex="$EXTRA --rate_limit=$(python3 -c "print($LOWRATE/$INSTANCES)") --rate_units=g --rate_limit_type=${RATE_TYPE:-SW}"; else ni=$INSTANCES_LOW; ex="$EXTRA"; fi
          stage_run "$ni" "$ex" "$end" "$k" "$SB";;
    off)  while el_lt "$end"; do sleep 0.2; done;;
    *) echo "bad stage $st"; exit 1;;
  esac
  elapsed=$end; BOUNDS="$BOUNDS${BOUNDS:+,}$elapsed"
done
wait $PA 2>/dev/null; [ -n "${PCH:-}" ] && wait $PCH 2>/dev/null; [ -n "${PCM:-}" ] && wait $PCM 2>/dev/null
[ -n "${SAMPLER:-}" ] && { kill $SAMPLER 2>/dev/null; wait $SAMPLER 2>/dev/null; }
[ $DRY -eq 1 ] || { pkill -f "run_rdma_server.py --exp $EXP" 2>/dev/null; pkill -f "ib_${EXP%_*}_${EXP#*_} -F" 2>/dev/null; }
# summary boundaries: stage ends (without the final one) plus the policy-change times
AT_TIMES=""; i=0; while [ $i -lt ${#ATS[@]} ]; do AT_TIMES="$AT_TIMES${AT_TIMES:+,}${ATS[$i]}"; i=$((i+2)); done
i=0; while [ $i -lt ${#CMDS[@]} ]; do AT_TIMES="$AT_TIMES${AT_TIMES:+,}${CMDS[$i]}"; i=$((i+2)); done
ALLB=$(python3 -c "
b=[float(x) for x in '${BOUNDS}'.split(',') if x][:-1]; at=[float(x) for x in '${AT_TIMES}'.split(',') if x]
print(','.join(str(x) for x in sorted(set(b+at))))")
echo "stage bounds (s): $ALLB   (stage ends: ${BOUNDS%,*}; policy changes at: ${AT_TIMES:-none})" | tee -a "$OUT/meta.txt"
[ -s "$OUT/counters.csv" ] && python3 "$HERE/parse_series.py" "$OUT/counters.csv" --stages "$ALLB" --end "$TOTAL" | tee -a "$OUT/meta.txt"
echo "logs in $OUT"
