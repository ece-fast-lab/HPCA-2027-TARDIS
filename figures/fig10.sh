#!/usr/bin/env bash
# Figure 10: NIC throughput under a 44.8 Gb/s guarantee when the upstream link retrains from Gen4 to Gen3 at 20 s.
#   figures/fig10.sh --recorded     plot the recorded runs in data/fig10/ if present, otherwise the last --live run in out/fig10/
#   figures/fig10.sh --live         run the four 60 s experiments on the testbed (about 6 minutes), then plot them
#   figures/fig10.sh <dir>          plot runs found in <dir>/{ddrr_measured,ddrr_static,ddrr_operator,drr_static}
# Output: out/fig10.pdf and the per-stage means.   Needs python3 with matplotlib.
#
# --live: the NIC (flow 0, 512 B RDMA writes, 8 processes) and the SSD (flow 1, fio 128 KB sequential reads) share the
# upstream egress. Each run starts at Gen4; at 20 s the root port retrains the link to Gen3. The link is returned to Gen4
# and the switch to its default policy when the script exits, also on Ctrl-C or an error.
#   ddrr_measured  D-DRR, guarantee 14000 DW/epoch (44.8 Gb/s) for the NIC, switch measures C_e   (cemode 1)
#   ddrr_static    D-DRR, same guarantee, C_e fixed at the Gen4 value (35000 DW/epoch)
#   ddrr_operator  as ddrr_static, and the host writes the Gen3 capacity (18400) at 35 s
#   drr_static     DRR with static weights 128:192 (NIC share 0.40)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"; mkdir -p out
D=${1:---recorded}; [ "$D" = "--recorded" ] && { D=data/fig10; [ -d "$D" ] || D=out/fig10; }
if [ "$D" = "--live" ]; then
  source sw/exp/lock.sh
  D=out/fig10; rm -rf "$D"; mkdir -p "$D"
  sw/preflight.sh || { echo "preflight failed: fix the items above first"; exit 1; }
  set +e +o pipefail; source sw/exp/env.sh
  ts() { sudo "$TARDIS_SET" "$SW_BDF" "$@" > /dev/null; }
  restore() { set +e; echo "restoring Gen4 and the default policy"; sw/link.sh 4
              ts cemode 0; ts ce 35000 35000; ts scheme 2; ts hdr 4; ts flow 0 up 128 1 0; ts flow 1 up 128 1 0; }
  trap restore EXIT
  GEN3=$(sw/link.sh --cmd 3)
  one() { # $1 name  $2 cemode  $3 scheme  $4 flowA  $5 flowB  [extra dynamic.sh options]
    local name=$1 cem=$2 sch=$3 fa=$4 fb=$5; shift 5
    echo; echo "=== $name"; sw/link.sh 4 || exit 1; ts cemode "$cem"
    CE_UP=35000 CE_DN=35000 REPORT=duration PERF_EXTRA="--disable_pcie_relaxed" OUT_ROOT="$ROOT/$D/runs" \
      sw/exp/dynamic.sh "$name" --ssd-b --scheme "$sch" --hdr 0 --flowA "$fa" --flowB "$fb" --stages full:60 --cmd 20 "$GEN3" "$@" 9<&-
    local r; r=$(ls -d "$D"/runs/*_dyn_"$name" | tail -1); ln -sfn "runs/$(basename "$r")" "$D/$name"
    [ -s "$D/$name/counters.csv" ] || { echo "ERROR: $name produced no counters.csv (see $r)"; exit 1; }
  }
  one ddrr_static   0 4 "128 1 14000" "128 1 0"
  one ddrr_operator 0 4 "128 1 14000" "128 1 0" --at 35 "ce 18400 18400"
  one ddrr_measured 1 4 "128 1 14000" "128 1 0"
  one drr_static    0 2 "128 1 0"     "192 1 0"
  restore; trap - EXIT; set -e -o pipefail
fi
python3 figures/plot_fig10.py out/fig10.pdf --guarantee 44.8 --event 20,35 --xlim 5,60 --ylim 15,92 \
  --note '|Gen3: static $C_e$ breaks it' \
  'D-DRR, switch measures $C_e$'="$D/ddrr_measured" 'D-DRR, static $C_e$'="$D/ddrr_static" \
  'DRR, static weight (0.40)'="$D/drr_static" 'D-DRR, operator sets $C_e$'="$D/ddrr_operator"
echo; echo "NIC throughput (Gb/s), mean per stage; guarantee 44.8, retrain at 20 s, operator writes C_e at 35 s"
python3 - "$D" <<'PY'
import csv, sys, os, statistics
d = sys.argv[1]
print("%-16s %12s %12s %12s" % ("run", "Gen4 5-19 s", "Gen3 22-34 s", "Gen3 37-59 s"))
for r in ("ddrr_measured", "ddrr_static", "ddrr_operator", "drr_static"):
    rows = list(csv.DictReader(open(os.path.join(d, r, "counters.csv"))))
    m = lambda a, b: statistics.mean([float(x["gbps0"]) for x in rows if a <= float(x["t"]) < b] or [float("nan")])
    print("%-16s %12.1f %12.1f %12.1f" % (r, m(5, 19), m(22, 34), m(37, 59)))
PY
