#!/usr/bin/env bash
# One run on the BlueField-2 (the baseline with an embedded PCIe switch): an SSD-like DOCA-DMA flow from the
# BlueField-2's Arm cores into host memory, together with RDMA writes from the client through the BlueField-2's NIC.
# Both send data to the host over the BlueField-2's upstream link. The TARDIS switch is not involved.
#
#   bf2_dma.sh <name> [options]
#     --nic-size N        RDMA message size in bytes (default 512; INSTANCES processes of ib_write_bw)
#     --no-nic / --no-dma run one flow alone
#     --duration S        measurement window (default 15)
#     --io-size B --io-depth D   DOCA-DMA transfers (default 65536 B, depth 2: the setting of the paper's BF2 bars)
#     --rw-ratio P        percentage of reads, BlueField-2 -> host memory (default 100)
#   bf2_dma.sh --check    exit 0 if the BlueField-2 can be reached and both programs are built
# The DPU program (sw/bf2_dma/dpu, built on the BlueField-2) is started and stopped over ssh as BF2_DPU through
# sw/bf2_dma/dpu/bf2_ctl.sh on the BlueField-2: either the forced command of this account's ssh key (BF2_CTL empty, the
# key gives no shell there), or, with a normal login, the path in BF2_CTL. See env.sh for the BF2_* settings.
# Output: $OUT_ROOT/<stamp>_<name>/ with dma_host.log (time-stamped 2 s reports of the host program), dma_dpu.log, the
# perftest logs (nic/) and result.txt (one line: ssd_gbps = the DOCA-DMA flow, nic_gbps, over the same window).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; source "$HERE/env.sh"
dpu() { if [ -n "${SSHPASS:-}" ] && command -v sshpass > /dev/null; then sshpass -e ssh -n -o ConnectTimeout=8 $BF2_SSH_OPTS "$BF2_DPU" $BF2_CTL "$@"
        else ssh -n -o BatchMode=yes -o ConnectTimeout=8 $BF2_SSH_OPTS "$BF2_DPU" $BF2_CTL "$@"; fi; }
if [ "${1:-}" = "--check" ]; then
  [ -x "$BF2_DMA_HOST" ] || { echo "BlueField-2: host program $BF2_DMA_HOST is not built"; exit 1; }
  [ "$(dpu check 2> /dev/null)" = ok ] || { echo "BlueField-2: cannot reach $BF2_DPU, or its DOCA-DMA program is not set up"; exit 1; }
  exit 0
fi
NAME=${1:?name}; shift
NSIZE=512; NIC=1; DMA=1; DUR=15; IOS=65536; IOD=2; RWR=100
while [ $# -gt 0 ]; do case "$1" in
  --nic-size) NSIZE=$2; shift 2;; --no-nic) NIC=0; shift;; --no-dma) DMA=0; shift;; --duration) DUR=$2; shift 2;;
  --io-size) IOS=$2; shift 2;; --io-depth) IOD=$2; shift 2;; --rw-ratio) RWR=$2; shift 2;; *) echo "unknown option $1"; exit 1;; esac; done
STAMP=$(date +%Y%m%d_%H%M%S); OUT="$OUT_ROOT/${STAMP}_$NAME"; mkdir -p "$OUT"
echo "name=$NAME bf2=1 nic=$NIC dma=$DMA nic_size=$NSIZE duration=$DUR dma_io=$IOS/qd$IOD/read$RWR% dma_core=$BF2_DMA_CORE nic_server_cores=$BF2_SERVER_CORES" >> "$OUT/meta.txt"

# ---- the DOCA-DMA flow: DPU program first, then the host program (it drives the transfers and reports every 2 s)
DPU_ON=0; HOSTP=""
stop_dpu() { [ $DPU_ON -eq 1 ] && dpu stop > "$OUT/dma_dpu.log" 2>&1; DPU_ON=0; return 0; }
trap stop_dpu EXIT
if [ $DMA -eq 1 ]; then
  n=$(dpu busy) || { echo "ERROR: cannot reach the BlueField-2 as $BF2_DPU"; exit 1; }
  [ "$n" = 0 ] || { echo "ERROR: doca_ssd_dpu is already running on the BlueField-2 (someone else's run?)"; exit 1; }
  pgrep -x doca_ssd_host > /dev/null && { echo "ERROR: doca_ssd_host is already running on this host"; exit 1; }
  T=$DUR; [ $NIC -eq 1 ] && T=$(( DUR + 20 ))               # the DMA flow starts first and outlasts the NIC run
  echo "+ [BlueField-2] start: io-depth $IOD, io-size $IOS, reads $RWR %, port $BF2_DMA_PORT" >> "$OUT/meta.txt"
  m=$(dpu start "$IOD" "$IOS" "$RWR" "$BF2_DMA_PORT"); DPU_ON=1
  [ "$m" = started ] || { echo "ERROR: BlueField-2: $m"; exit 1; }
  c="taskset -c $BF2_DMA_CORE $BF2_DMA_HOST -p ${BF2_BDF#0000:} --dpu-ip $BF2_DPU_IP --dpu-port $BF2_DMA_PORT --io-depth $IOD --io-size $IOS --duration $T --rw-ratio $RWR"
  echo "+ $c" >> "$OUT/meta.txt"
  ( stdbuf -oL $c 2>&1 | while IFS= read -r l; do echo "$(date +%s.%N) $l"; done > "$OUT/dma_host.log" ) & HOSTP=$!
  sleep 6
  grep -q '\[STATS\]' "$OUT/dma_host.log" || { echo "ERROR: the DOCA-DMA host program reports no transfers:"; tail -5 "$OUT/dma_host.log"; exit 1; }
fi
# ---- RDMA writes through the BlueField-2's NIC
if [ $NIC -eq 1 ]; then
  OUT_ROOT="$OUT/nic" NIC_A_BDF="$BF2_BDF" NIC_A_IP="$BF2_IP" PEER_NET_A="$PEER_NET_BF2" SERVER_CORES_A="$BF2_SERVER_CORES" REPORT=duration \
    "$HERE/run_pair.sh" bw write_bw "$NSIZE" "$NSIZE" --only A --duration "$DUR" 2>&1 | grep -E "^(steady state|ERROR)" | tee -a "$OUT/meta.txt"
  ce=$(grep -h '^client_end=' "$OUT"/nic/*_bw/meta.txt 2>/dev/null | tail -1 | cut -d= -f2)
  [ -n "$ce" ] && [ $DMA -eq 1 ] && python3 -c "print($ce - $DUR + 2, $ce - 2)" > "$OUT/window.txt"
  [ $DMA -eq 1 ] && { kill -0 $HOSTP 2>/dev/null || echo "WARNING: the DOCA-DMA flow ended before the NIC run was collected" | tee -a "$OUT/meta.txt"; }
fi
[ -n "$HOSTP" ] && wait $HOSTP
stop_dpu
python3 "$HERE/summarize.py" "$OUT" | tee "$OUT/result.txt"
