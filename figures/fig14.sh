#!/usr/bin/env bash
# Figure 14: simulated shares of 24 flows across one to three switch levels (cycle-level model, no hardware).
#   figures/fig14.sh              re-run the 30 model runs, then plot      (about 15 minutes with 24 processes; JOBS=<n> to change)
#   figures/fig14.sh --recorded   plot the recorded runs in data/fig14/    (seconds)
# The model is deterministic: a re-run reproduces data/fig14/shares.csv exactly (checked at the end).
# Output: out/fig14.pdf (+ out/fig14/shares.csv for a re-run).   Needs python3 with matplotlib.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"; mkdir -p out
JOBS=${JOBS:-$(nproc)}
if [ "${1:-}" = "--recorded" ]; then CSV=data/fig14/shares.csv
else
  W=out/fig14; rm -rf "$W"; mkdir -p "$W/runs"; CSV=$W/shares.csv
  # run name -> epochs (10 us each): 6 ms for the steady panels, 15 ms for the bursty panel
  : > "$W/list.txt"
  for lv in 1 2 3; do
    for s in RR DRR ADRR; do echo "600|HE sizes L$lv spread $s" >> "$W/list.txt"; echo "1500|HE bursty L$lv spread $s" >> "$W/list.txt"; done
    for s in RR DRR DRRt DDRR; do echo "600|HE guar L$lv spread $s" >> "$W/list.txt"; done
  done
  echo "running $(wc -l < "$W/list.txt") model runs with $JOBS processes (logs in $W/runs/)"
  run_one() { local ep=${1%%|*} name=${1#*|} f; f="$2/runs/$(echo "$name" | tr ' ' '_')"
              TARDIS_TENANT_CSV="$f.csv" python3 model/tardis_hier_model.py --epochs "$ep" --only "$name" > "$f.log" 2>&1 \
                && echo "  done: $name" || { echo "  FAILED: $name (see $f.log)"; return 1; }; }
  export -f run_one
  tr '\n' '\0' < "$W/list.txt" | xargs -0 -P "$JOBS" -I{} bash -c 'run_one "$1" "$2"' _ {} "$W"
  python3 - "$W" <<'PY'
import sys, glob, csv, os
w = sys.argv[1]; want = [l.strip().split("|")[1] for l in open(os.path.join(w, "list.txt"))]
blocks = {}
for f in glob.glob(os.path.join(w, "runs", "*.csv")):
    cur = None
    for line in open(f):
        if line.startswith("name,"): cur = line.strip().split(",", 1)[1]; blocks[cur] = []
        if cur: blocks[cur].append(line)
with open(os.path.join(w, "shares.csv"), "w") as out:
    for n in want: out.writelines(blocks[n])
print("merged", len(want), "runs ->", os.path.join(w, "shares.csv"))
PY
fi
python3 figures/plot_fig14.py "$CSV" out/fig14.pdf 350 25 80 single
python3 figures/check_fig14.py "$CSV"
