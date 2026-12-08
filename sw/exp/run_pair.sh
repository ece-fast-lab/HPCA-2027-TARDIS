#!/usr/bin/env bash
# One experiment: program the switch, run perftest on both switch-side NICs at once, log per-second throughput.
#
#   run_pair.sh <name> <exp> <sizeA> <sizeB> [options]
#     exp     write_bw | read_bw | send_bw | write_lat | read_lat   (perftest tool; see "direction" below)
#     sizeA/B message size per NIC (64, 128, 512, 4K ...). Messages > 512 B are split into 512 B TLPs by the NIC.
#   options:
#     --scheme N          0 RR, 1 WRR, 2 DRR, 3 A-DRR, 4 D-DRR               (default: leave as is)
#     --flowA "Q w g" / --flowB "Q w g"   policy for the direction under test  (default: leave as is)
#     --dir up|dn         which flow registers the --flow options program (default: inferred from exp/role)
#     --role server|client  role of the switch-side NICs (default server)
#     --duration S        seconds (default 20) for REPORT=infinite/duration; REPORT=iters uses ITERS iterations instead
#     --hdr N             HDR_DW charged per MemWr
#     --omax N            read window in DW
#     --only A|B          run only one NIC (solo baseline); the other NIC's servers and clients are not started
#     --dbg-at S          take a `tardis_set dbg` snapshot S seconds after the clients start (saved in meta.txt and printed;
#                         egress pages per DBG_EGRESSES)
#     --sample S          sample the switch counters every S seconds for the whole run (counters.csv; see sample_counters.sh)
#     --mixA "128:4,512:4"  NIC A's processes as size:count groups (mixed TLP sizes within one flow); counts must sum to
#     --mixB "..."          INSTANCES (or --instB); each group gets its own ports and cores. sizeA/sizeB are ignored for a mixed NIC
#     --expB EXP          perftest tool for NIC B when different from NIC A (e.g. A write_lat probe, B write_bw background)
#     --instB N           processes for NIC B (default INSTANCES); e.g. --expB write_bw --instB 8 with INSTANCES=1 for a latency probe on A
#     --no-peer           start only the switch-side processes and print the peer commands (run them by hand)
#     --dry-run           print everything, run nothing
#
# Direction seen by the switch when the switch-side NIC is the SERVER:
#   write_bw / send_bw : the peer writes into this host -> NIC does MemWr upstream  -> "up" registers
#   read_bw            : the peer reads this host       -> NIC does MemRd upstream  -> "dn" registers
# With --role client the directions swap (write_bw client reads its own memory = MemRd upstream, etc.).
#
# Output: $OUT_ROOT/<timestamp>_<name>/{A.log,B.log,meta.txt}; parse with parse_perftest.py.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; source "$HERE/env.sh"
NAME=${1:?name}; EXP=${2:?exp}; SIZE_A=${3:?sizeA}; SIZE_B=${4:?sizeB}; shift 4
SCHEME=""; FLOW_A=""; FLOW_B=""; DIR=""; ROLE=server; DUR=20; HDR=""; OMAX=""; NOPEER=0; DRY=0; ONLY=""; DBGAT=""; SAMPLE=""; EXP_B=""; INST_B=""; MIX_A=""; MIX_B=""
while [ $# -gt 0 ]; do case "$1" in
  --scheme) SCHEME=$2; shift 2;; --flowA) FLOW_A=$2; shift 2;; --flowB) FLOW_B=$2; shift 2;; --dir) DIR=$2; shift 2;;
  --role) ROLE=$2; shift 2;; --duration) DUR=$2; shift 2;; --hdr) HDR=$2; shift 2;; --omax) OMAX=$2; shift 2;;
  --only) ONLY=$2; shift 2;; --dbg-at) DBGAT=$2; shift 2;; --sample) SAMPLE=$2; shift 2;; --expB) EXP_B=$2; shift 2;; --instB) INST_B=$2; shift 2;;
  --mixA) MIX_A=$2; shift 2;; --mixB) MIX_B=$2; shift 2;;
  --no-peer) NOPEER=1; shift;; --dry-run) DRY=1; shift;; *) echo "unknown option $1"; exit 1;; esac; done
EXP_B=${EXP_B:-$EXP}; INST_B=${INST_B:-${INSTANCES_B:-$INSTANCES}}

if [ -z "$DIR" ]; then
  case "$EXP:$ROLE" in read_bw:server|read_lat:server|write_bw:client|send_bw:client|write_lat:client) DIR=dn;; *) DIR=up;; esac
fi
# resolve only the NICs this run uses (with the SSD on DSP0 there is no IB device behind NIC_B_BDF)
DEV_A=mlx5_A; DEV_B=mlx5_B
[ "$ONLY" != B ] && { DEV_A=$(ibdev_of "$NIC_A_BDF") || { [ $DRY -eq 1 ] || exit 1; }; }
[ "$ONLY" != A ] && { DEV_B=$(ibdev_of "$NIC_B_BDF") || { [ $DRY -eq 1 ] || exit 1; }; }
STAMP=$(date +%Y%m%d_%H%M%S); OUT="$OUT_ROOT/${STAMP}_$NAME"; mkdir -p "$OUT"
run() { echo "+ $*" | tee -a "$OUT/meta.txt"; [ $DRY -eq 1 ] || "$@"; }

# ---- switch policy
[ -n "$SCHEME" ] && run sudo "$TARDIS_SET" "$SW_BDF" scheme "$SCHEME"
[ -n "$HDR" ]    && run sudo "$TARDIS_SET" "$SW_BDF" hdr "$HDR"
[ -n "$OMAX" ]   && run sudo "$TARDIS_SET" "$SW_BDF" omax "$OMAX"
[ -n "$FLOW_A" ] && run sudo "$TARDIS_SET" "$SW_BDF" flow $NIC_A_FLOW $DIR $FLOW_A
[ -n "$FLOW_B" ] && run sudo "$TARDIS_SET" "$SW_BDF" flow $NIC_B_FLOW $DIR $FLOW_B
{ echo "name=$NAME exp=$EXP expB=$EXP_B sizeA=$SIZE_A sizeB=$SIZE_B mixA='$MIX_A' mixB='$MIX_B' role=$ROLE dir=$DIR duration=$DUR instances=$INSTANCES instancesB=$INST_B qps=$QPS map=v$MAP_VERSION extraA='$PERF_EXTRA_A' extraB='$PERF_EXTRA_B'"; echo "devA=$DEV_A ($NIC_A_BDF) devB=$DEV_B ($NIC_B_BDF)"; echo "--- switch registers"; [ $DRY -eq 1 ] || sudo "$TARDIS_SET" "$SW_BDF" show; } >> "$OUT/meta.txt"

# ---- perftest common flags: per-second reporting, gbits, duration on the client only
SRV="$LAUNCH_DIR/run_rdma_server.py"; CLI="$LAUNCH_DIR/run_rdma_client.py"
peer_dev() { echo "\$(ls /sys/class/net/$1/device/infiniband)"; }   # evaluated on the peer
case "$REPORT" in
  duration) SRV_RUN="";            CLI_RUN="-D $DUR";   CLI_TMO="";;
  iters)    SRV_RUN="-n $ITERS";   CLI_RUN="-n $ITERS"; CLI_TMO="";;
  *)        SRV_RUN="--run-infinitely${PERIOD:+ -D $PERIOD}"; CLI_RUN="$SRV_RUN"; CLI_TMO="timeout $DUR ";;   # PERIOD: report interval (perftest default 5 s)
esac
# perftest flags passed verbatim; the launcher's QP option emits --num_of_qps, which perftest 6.x does not accept, so QPs go here as -q
EXTRA="--report_gbits${PERF_EXTRA:+ $PERF_EXTRA}"; [ "$QPS" -gt 1 ] && EXTRA="$EXTRA -q $QPS"   # PERF_EXTRA: e.g. "-l 16" (post list) or "-t 256" (tx depth)
EXTRA_A="$EXTRA${PERF_EXTRA_A:+ $PERF_EXTRA_A}"; EXTRA_B="$EXTRA${PERF_EXTRA_B:+ $PERF_EXTRA_B}"
is_lat() { case "$1" in *_lat) return 0;; *) return 1;; esac; }
run_flags() { if is_lat "$1"; then echo "-n ${LAT_ITERS:-200000}"; else echo "$2"; fi; }   # latency tools: iterations, not duration
lat_extra() { if is_lat "$1"; then echo "$2" | sed -E 's/ ?--report_gbits//; s/ ?-l [0-9]+//; s/ ?-q [0-9]+//'; else echo "$2"; fi; }   # bw-only flags dropped for *_lat
peer_cmd() {   # $1 peer-netdev $2 host-ip $3 size $4 cores $5 port $6 exp $7 instances $8 extra
  local tmo="$CLI_TMO" ex; is_lat "$6" && tmo=""; ex=$(lat_extra "$6" "$8")
  echo "${tmo}python3 $PEER_LAUNCH_DIR/run_rdma_client.py --exp $6 --hosts $2 --start-port $5 -i $7 --ib-dev $(peer_dev $1) --gid-idx $PEER_GID_IDX --cores $4 -s $3 $(run_flags $6 "$CLI_RUN") --extra='$ex'"
}
local_server() { # $1 dev $2 size $3 cores $4 port $5 log $6 exp $7 instances $8 extra
  local rf ex; rf=$(run_flags "$6" "$SRV_RUN"); ex=$(lat_extra "$6" "$8")
  echo "+ python3 $SRV --exp $6 --start-port $4 -i $7 --ib-dev $1 --gid-idx $GID_IDX --cores $3 -s $2 $rf --extra='$ex'" | tee -a "$OUT/meta.txt"
  [ $DRY -eq 1 ] || python3 "$SRV" --exp "$6" --start-port "$4" -i "$7" --ib-dev "$1" --gid-idx "$GID_IDX" --cores "$3" -s "$2" $rf --extra="$ex" > "$5" 2>&1 &
}
dbg_snapshot() { for e in $DBG_EGRESSES; do if [ "$MAP_VERSION" -ge 3 ]; then sudo "$TARDIS_SET" "$SW_BDF" -e "$e" dbg; else sudo "$TARDIS_SET" "$SW_BDF" dbg; fi; done 2>&1; }
SAMPLER=""
start_sampler() { [ -n "$SAMPLE" ] && [ $DRY -eq 0 ] && { "$HERE/sample_counters.sh" "$OUT/counters.csv" "$SAMPLE" > /dev/null 2>&1 & SAMPLER=$!; }; return 0; }
stop_sampler()  { [ -n "$SAMPLER" ] && kill "$SAMPLER" 2>/dev/null; return 0; }

# core list helpers for mixed-size groups: expand "60-63,70" -> list; take the next n cores as "a,b,c"
expand_cores() { local out=""; local IFS=,; for r in $1; do case "$r" in *-*) for c in $(seq ${r%-*} ${r#*-}); do out="$out $c"; done;; *) out="$out $r";; esac; done; echo "${out# }"; }
take_cores()   { echo "$1" | tr ' ' '\n' | sed -n "$2,$3p" | paste -sd,; }
# servers for one NIC: single size, or size:count groups on consecutive ports/cores
servers_for() { # $1 dev $2 size $3 cores $4 port $5 log $6 exp $7 instances $8 extra $9 mix
  if [ -z "$9" ]; then local_server "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8"; return; fi
  local cl; cl=$(expand_cores "$3"); local off=0 gi=0; local IFS=,
  for g in $9; do local sz=${g%:*} n=${g#*:}; local cores; cores=$(take_cores "$cl" $((off+1)) $((off+n)))
    local_server "$1" "$sz" "$cores" $(( $4 + off )) "${5%.log}.g$gi.log" "$6" "$n" "$8"; off=$((off+n)); gi=$((gi+1)); done
}
clients_for() { # $1 peer-netdev $2 host-ip $3 size $4 cores $5 port $6 exp $7 instances $8 extra $9 mix  -> one command (groups chained with &; wait)
  if [ -z "$9" ]; then peer_cmd "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8"; return; fi
  local cl; cl=$(expand_cores "$4"); local off=0 cmd=""; local IFS=,
  for g in $9; do local sz=${g%:*} n=${g#*:}; local cores; cores=$(take_cores "$cl" $((off+1)) $((off+n)))
    cmd="$cmd$(peer_cmd "$1" "$2" "$sz" "$cores" $(( $5 + off )) "$6" "$n" "$8") & "; off=$((off+n)); done
  echo "${cmd}wait"
}
if [ "$ROLE" = server ]; then
  [ "$ONLY" != B ] && servers_for "$DEV_A" "$SIZE_A" "$SERVER_CORES_A" $PORT_A "$OUT/A.log" "$EXP"   "$INSTANCES" "$EXTRA_A" "$MIX_A"
  [ "$ONLY" != A ] && servers_for "$DEV_B" "$SIZE_B" "$SERVER_CORES_B" $PORT_B "$OUT/B.log" "$EXP_B" "$INST_B"    "$EXTRA_B" "$MIX_B"
  # wait until every server listens (starting them takes longer while fio loads the host), at most 60 s
  if [ $DRY -eq 0 ]; then
    ports=""; [ "$ONLY" != B ] && ports="$(seq $PORT_A $((PORT_A + INSTANCES - 1)))"; [ "$ONLY" != A ] && ports="$ports $(seq $PORT_B $((PORT_B + INST_B - 1)))"
    for p in $ports; do t=0; until ss -ltn 2>/dev/null | grep -q ":$p "; do sleep 0.2; t=$((t + 1)); [ $t -ge 300 ] && { echo "server port $p not listening after 60 s" >&2; break 2; }; done; done
    sleep 0.5
  fi
  start_sampler
  CA=$(clients_for "$PEER_NET_A" "${NIC_A_IP:?NIC_A_IP not set in env.sh}" "$SIZE_A" "$CLIENT_CORES_A" $PORT_A "$EXP"   "$INSTANCES" "$EXTRA_A" "$MIX_A")
  CB=$(clients_for "$PEER_NET_B" "${NIC_B_IP:?NIC_B_IP not set in env.sh}" "$SIZE_B" "$CLIENT_CORES_B" $PORT_B "$EXP_B" "$INST_B"    "$EXTRA_B" "$MIX_B")
  [ "$ONLY" = B ] && CA=""; [ "$ONLY" = A ] && CB=""
  if [ $NOPEER -eq 1 ] || [ $DRY -eq 1 ]; then
    echo "run on the peer now:"; [ -n "$CA" ] && echo "  $CA"; [ -n "$CB" ] && echo "  $CB"
    [ $DRY -eq 1 ] && exit 0
    echo "servers run for $((DUR + 15)) s then stop (client output stays on the peer's terminal)"; sleep $((DUR + 15))
  else
    PA=""; PB=""
    if [ -n "$CA" ]; then
      if [ "$PEER" = local ]; then echo "+ $CA" | tee -a "$OUT/meta.txt"; bash -c "$CA" > "$OUT/A.client.log" 2>&1 & PA=$!
      else echo "+ ssh $PEER $CA" | tee -a "$OUT/meta.txt"; ssh -n "$PEER" "$CA" > "$OUT/A.client.log" 2>&1 & PA=$!; fi
    fi
    if [ -n "$CB" ]; then
      if [ "$PEER" = local ]; then echo "+ $CB" | tee -a "$OUT/meta.txt"; bash -c "$CB" > "$OUT/B.client.log" 2>&1 & PB=$!
      else echo "+ ssh $PEER $CB" | tee -a "$OUT/meta.txt"; ssh -n "$PEER" "$CB" > "$OUT/B.client.log" 2>&1 & PB=$!; fi
    fi
    if [ -n "$DBGAT" ]; then
      sleep "$DBGAT"; echo "--- debug snapshot at ${DBGAT}s" | tee -a "$OUT/meta.txt"; dbg_snapshot | tee -a "$OUT/meta.txt"
    fi
    wait $PA $PB; echo "client_end=$(date +%s.%N)" >> "$OUT/meta.txt"; sleep 2
  fi
  stop_sampler
  for x in "$EXP" "$EXP_B"; do pkill -f "run_rdma_server.py --exp $x" 2>/dev/null; pkill -f "ib_${x%_*}_${x#*_} -F" 2>/dev/null; done
else
  # switch-side NICs are the clients: the peer must already run servers (print the commands first)
  echo "peer servers needed (start them first):"
  echo "  python3 $PEER_LAUNCH_DIR/run_rdma_server.py --exp $EXP --start-port $PORT_A -i $INSTANCES --ib-dev $(peer_dev $PEER_NET_A) --gid-idx $PEER_GID_IDX -s $SIZE_A $(run_flags $EXP "$SRV_RUN") --extra='$EXTRA_A'"
  echo "  python3 $PEER_LAUNCH_DIR/run_rdma_server.py --exp $EXP_B --start-port $PORT_B -i $INST_B --ib-dev $(peer_dev $PEER_NET_B) --gid-idx $PEER_GID_IDX -s $SIZE_B $(run_flags $EXP_B "$SRV_RUN") --extra='$EXTRA_B'"
  [ $DRY -eq 1 ] && exit 0
  read -r -p "press enter when the peer servers are up " _
  start_sampler
  $CLI_TMO python3 "$CLI" --exp "$EXP" --hosts "${PEER_IP_A:?set PEER_IP_A}" --start-port $PORT_A -i "$INSTANCES" --ib-dev "$DEV_A" --gid-idx "$GID_IDX" --cores "$CLIENT_CORES_A" -s "$SIZE_A" $(run_flags $EXP "$CLI_RUN") --extra="$EXTRA_A" > "$OUT/A.log" 2>&1 &
  $CLI_TMO python3 "$CLI" --exp "$EXP_B" --hosts "${PEER_IP_B:?set PEER_IP_B}" --start-port $PORT_B -i "$INST_B" --ib-dev "$DEV_B" --gid-idx "$GID_IDX" --cores "$CLIENT_CORES_B" -s "$SIZE_B" $(run_flags $EXP_B "$CLI_RUN") --extra="$EXTRA_B" > "$OUT/B.log" 2>&1 &
  if [ -n "$DBGAT" ]; then sleep "$DBGAT"; echo "--- debug snapshot at ${DBGAT}s" | tee -a "$OUT/meta.txt"; dbg_snapshot | tee -a "$OUT/meta.txt"; fi
  wait; stop_sampler
fi
for f in A.log B.log A.client.log B.client.log; do [ -s "$OUT/$f" ] && { echo "--- $f (last 3 lines)"; tail -3 "$OUT/$f"; }; done
python3 "$HERE/parse_perftest.py" "$OUT" | tee -a "$OUT/meta.txt"
[ -s "$OUT/counters.csv" ] && python3 "$HERE/parse_series.py" "$OUT/counters.csv" | tee -a "$OUT/meta.txt"
echo "logs in $OUT"
