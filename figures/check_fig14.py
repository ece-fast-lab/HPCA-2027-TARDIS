#!/usr/bin/env python3
"""Print the numbers quoted in the paper for Figure 14 from a shares CSV, and compare a re-run with the recorded data.
   check_fig14.py <shares.csv> [recorded.csv]"""
import sys, csv, statistics, os
def load(p):
    runs = {}; cur = None
    for r in csv.reader(open(p)):
        if not r: continue
        if r[0] == "name": cur = {"epochs": []}; runs[r[1]] = cur
        elif r[0] == "target": cur["target"] = [float(v) for v in r[1:]]
        else: cur["epochs"].append([float(v) for v in r[1:]])
    return runs
def samples(run, idx, win, denom=None, e0=350):
    ep = run["epochs"][e0:]; out = []
    for w0 in range(0, len(ep) - win + 1, win):
        blk = ep[w0:w0 + win]; out += [sum(e[i] for e in blk) / win / (denom if denom else run["target"][i]) for i in idx]
    return out
src = sys.argv[1]; runs = load(src)
print("\nFigure 14 values (share / target; guaranteed panel in % of the root link, guarantee = 8 %)")
print("%-10s %-8s %-22s %-22s %-22s" % ("levels", "scheme", "mixed sizes med [min,max]", "bursty (8 flows) median", "guaranteed mean [min,max] %"))
for lv in (1, 2, 3):
    for s in ("RR", "DRR", "ADRR", "DRRt", "DDRR"):
        cells = []
        r = runs.get(f"HE sizes L{lv} spread {s}")
        cells.append("%.2f [%.2f,%.2f]" % (statistics.median(x := samples(r, range(24), 25)), min(x), max(x)) if r else "-")
        r = runs.get(f"HE bursty L{lv} spread {s}")
        if r:
            cells.append("%.2f" % statistics.median(samples(r, range(8), 80)))     # flows 0-7 are the bursty ones
        else: cells.append("-")
        r = runs.get(f"HE guar L{lv} spread {s}")
        cells.append("%.1f [%.1f,%.1f]" % (statistics.mean(x := samples(r, range(6), 25, 0.01)), min(x), max(x)) if r else "-")
        print("%-10s %-8s %-26s %-22s %-22s" % (f"{lv} level(s)", s, *cells))
rec = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(__file__), "..", "data", "fig14", "shares.csv")
if os.path.abspath(rec) != os.path.abspath(src) and os.path.exists(rec):
    ref = load(rec); bad = [n for n in runs if n not in ref or ref[n]["epochs"] != runs[n]["epochs"]]
    print("\nre-run vs recorded data: " + ("IDENTICAL for all %d runs" % len(runs) if not bad else "DIFFERENT in %d runs: %s" % (len(bad), bad[:5])))
