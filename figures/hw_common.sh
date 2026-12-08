# Shared helpers of the hardware figure scripts (sourced). Sets ROOT, FIG, D (data directory) and MODE.
#   <script> --recorded   plot recorded runs without running: those in data/<fig>/ if present (they are on our testbed,
#                         not in the repository), otherwise those of the last --live run in out/<fig>/
#   <script> --live       run on the testbed (results in out/<fig>/), then plot
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"; mkdir -p out
MODE=${1:---recorded}
case "$MODE" in
  --recorded) D=data/$FIG; [ -e "$D/results.txt" ] || D=out/$FIG;;
  --live)     source sw/exp/lock.sh
              D=out/$FIG; rm -rf "$D"; mkdir -p "$D"
              sw/preflight.sh || { echo "preflight failed: fix the items above first"; exit 1; }
              source sw/exp/env.sh
              ts() { sudo "$TARDIS_SET" "$SW_BDF" "$@" > /dev/null; }
              restore() { echo "restoring the default policy"; ts cemode 0; ts ce 35000 35000; ts scheme 2; ts hdr 4; ts flow 0 up 128 1 0; ts flow 1 up 128 1 0; }
              trap restore EXIT;;
  *) echo "usage: $0 [--recorded|--live]"; exit 1;;
esac
# point <tags> <ssd_nic.sh options...>: one run; appends "<tags> <results>" to $D/results.txt. A run in which the NIC
# reports nothing (the clients occasionally fail to connect) is repeated once.
point() {
  local tags=$1 line n; shift
  for n in 1 2; do
    line=$(OUT_ROOT="$ROOT/$D/runs" sw/exp/ssd_nic.sh "$(echo "$tags" | tr ' =' '__')" "$@" 9<&- | tail -1)
    case " $* " in *" --no-nic "*) break;; esac
    case "$line" in *nic_gbps=*|*lat_p50=*) break;; esac
    echo "  no NIC result for [$tags], retrying"; sleep 5
  done
  echo "$tags $line" | tee -a "$D/results.txt"
}
