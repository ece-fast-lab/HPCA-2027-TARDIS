#!/bin/bash
# Runs on the BlueField-2: starts and stops the DOCA-DMA program for sw/exp/bf2_dma.sh, and nothing else.
# Meant as the forced command of the ssh key that the host account uses, so that the key gives no shell here:
#   command="/opt/tardis-ae/dpu/bf2_ctl.sh",restrict ssh-ed25519 AAAA... tardis-ae
# Requests (the ssh command line of the caller): check | busy | start <depth> <io-size> <read-%> [port] | stop
set -u
DIR=${TARDIS_BF2_DIR:-$(cd "$(dirname "$0")" && pwd)}     # this script sits next to build/doca_ssd_dpu
PCI=${TARDIS_BF2_PCI:-03:00.0}                           # the BlueField-2's own device, seen from its Arm side
LOG=/tmp/tardis_bf2_dpu.$(id -un).log; PIDF=/tmp/tardis_bf2_dpu.$(id -un).pid
set -f; set -- ${SSH_ORIGINAL_COMMAND:-$*}
num() { local v; for v in "$@"; do case "$v" in ''|*[!0-9]*) echo "ERROR: not a number: $v"; exit 2;; esac; done; }
mine() { local p; p=$(cat "$PIDF" 2>/dev/null) || return 1; num "$p"; [ "$(ps -o comm= -p "$p" 2>/dev/null)" = doca_ssd_dpu ] && echo "$p"; }
case "${1:-}" in
  check) [ -x "$DIR/build/doca_ssd_dpu" ] && echo ok || { echo "ERROR: $DIR/build/doca_ssd_dpu is not built"; exit 1; };;
  busy)  pgrep -x doca_ssd_dpu | wc -l;;
  start) num "${2:-}" "${3:-}" "${4:-}" "${5:-12345}"
         [ "$(pgrep -x doca_ssd_dpu | wc -l)" = 0 ] || { echo "ERROR: doca_ssd_dpu is already running"; exit 3; }
         cd "$DIR" || exit 1
         nohup ./build/doca_ssd_dpu -p "$PCI" --listen-port "${5:-12345}" --io-depth "$2" --io-size "$3" --rw-ratio "$4" > "$LOG" 2>&1 < /dev/null &
         echo $! > "$PIDF"
         for i in $(seq 1 40); do grep -q 'Waiting for connection' "$LOG" 2>/dev/null && { echo started; exit 0; }; sleep 0.5; done
         echo "ERROR: doca_ssd_dpu did not start:"; tail -5 "$LOG"; exit 1;;
  stop)  if p=$(mine); then kill "$p" 2>/dev/null; sleep 1; kill -9 "$p" 2>/dev/null; fi
         rm -f "$PIDF"; tail -40 "$LOG" 2>/dev/null; exit 0;;
  *)     echo "ERROR: unknown request (check | busy | start <depth> <io-size> <read-%> [port] | stop)"; exit 2;;
esac
