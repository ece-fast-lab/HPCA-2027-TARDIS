#!/usr/bin/env bash
# Figure 13: post-synthesis LUT usage and dynamic power of one egress scheduler across flow counts and ingress ports.
# Plots the recorded Vivado 2021.2 reports (xcvc1902, out-of-context, 250 MHz) in data/fig13/; synthesis is not re-run.
# Output: out/fig13.pdf.   Needs python3 with matplotlib.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"; mkdir -p out
python3 figures/plot_fig13.py data/fig13/scalability_sweep.csv out/fig13.pdf
echo; echo "post-synthesis points (data/fig13/):"
python3 - <<'PY'
import csv
pw = {(r["n_flow"], r["n_in"], r["stage"]): r for r in csv.DictReader(open("data/fig13/scalability_power.csv"))}
print("%6s %6s %10s %10s %12s" % ("flows", "inputs", "LUTs", "LUTRAM", "dynamic W"))
for r in csv.DictReader(open("data/fig13/scalability_sweep.csv")):
    if r["stage"] != "synth": continue
    p = pw.get((r["n_flow"], r["n_in"], "synth"))
    print("%6s %6s %10s %10s %12s" % (r["n_flow"], r["n_in"], r["luts"], r["lutram"], p["dynamic_w"] if p else "-"))
PY
