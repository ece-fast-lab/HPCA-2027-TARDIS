#!/usr/bin/env python3
"""Summarise a counters.csv from sample_counters.sh: per-stage mean throughput/share of the two flows and the
convergence time after each stage boundary (first sample from which the share stays within TOL of the stage mean).
   parse_series.py counters.csv [--stages 20,40,60] [--tol 0.03] [--settle 6] [--end 90] [--tail 10]
Stage boundaries are seconds since the sampler started; without --stages the whole series is one stage.
--settle S drops the first S seconds of every stage from the means (NIC B's processes restart at each stage and need
~2 s to reconnect, during which A runs alone); --end T ignores samples after T (the run's planned end).
--tail T takes the stage mean over its last T seconds (default 10: past the multi-second reconnect ramp of B's processes).
Quanta are reported at the middle of the steady window."""
import sys, csv, statistics
def main(argv):
    path = argv[0]; bounds = []; tol = 0.03; settle = 6.0; end = None; tail = 10.0
    for i, a in enumerate(argv):
        if a == "--stages": bounds = [float(x) for x in argv[i + 1].split(",") if x]
        if a == "--tol": tol = float(argv[i + 1])
        if a == "--settle": settle = float(argv[i + 1])
        if a == "--end": end = float(argv[i + 1])
        if a == "--tail": tail = float(argv[i + 1])
    rows = [r for r in csv.DictReader(open(path))]
    if end is not None: rows = [r for r in rows if float(r["t"]) <= end]
    if not rows: print("empty series"); return
    t = [float(r["t"]) for r in rows]; g0 = [float(r["gbps0"]) for r in rows]; g1 = [float(r["gbps1"]) for r in rows]
    sh = [float(r["share0"]) for r in rows]; q0 = [int(r["q0"]) for r in rows]; q1 = [int(r["q1"]) for r in rows]
    st0 = [int(r["stall0"]) for r in rows]; st1 = [int(r["stall1"]) for r in rows]
    edges = [0.0] + bounds + [t[-1] + 1e-9]
    print(f"series: {len(rows)} samples over {t[-1]:.1f} s; stages at {bounds}; means over the last {tail} s of each stage (settle {settle} s)")
    for k in range(len(edges) - 1):
        idx = [i for i in range(len(t)) if edges[k] <= t[i] < edges[k + 1]]
        if not idx: continue
        # settle: skip the first `settle` seconds of the stage for the mean, then find when the share first stays within tol
        # steady window: the last `tail` seconds of the stage (past the restart ramp), at least the post-settle part
        st_end = min(edges[k + 1], t[-1]); lo = [i for i in idx if t[i] >= max(edges[k] + settle, st_end - tail)] or [i for i in idx if t[i] >= edges[k] + settle] or idx
        m0, m1 = statistics.mean(g0[i] for i in lo), statistics.mean(g1[i] for i in lo)
        ms = m0 / (m0 + m1) if (m0 + m1) else 0.0            # share from the stage's mean throughputs
        conv = None
        for j, i in enumerate(idx):
            if all(abs(sh[x] - ms) <= tol for x in idx[j:]): conv = t[i] - edges[k]; break
        mid = lo[len(lo) // 2]; qa = f"Q(mid) {q0[mid]}:{q1[mid]}"
        print(f"  stage {k} [{edges[k]:6.1f},{min(edges[k+1], t[-1]):6.1f}) n={len(idx):3d} flow0 {m0:6.2f} Gb/s  flow1 {m1:6.2f} Gb/s  share0 {ms:.3f}"
              f"  converged after {conv if conv is not None else float('nan'):5.1f} s  {qa}  stall {statistics.mean(st0[i] for i in lo):.0f}/{statistics.mean(st1[i] for i in lo):.0f} cyc/epoch")
if __name__ == "__main__":
    main(sys.argv[1:] or ["counters.csv"])
