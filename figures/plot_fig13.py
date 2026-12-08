#!/usr/bin/env python3
"""Egress-scheduler scalability figure (Figure 13).
Input: data/fig13/scalability_sweep.csv (Vivado 2021.2, xcvc1902, out-of-context, 250 MHz).
Left: LUTs after synthesis vs flows per egress for 2/4/8 ingress ports (queue memory hatched for N_IN = 2).
Right: vectorless dynamic power estimate (report_power after synthesis, 12.5 % toggle rate) for the same points; static power is the device floor and is quoted in the text."""
import sys, csv, os
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
plt.rcParams.update({"font.size": 7, "axes.labelsize": 7, "xtick.labelsize": 6.5, "ytick.labelsize": 6.5, "legend.fontsize": 7})   # drawn at column width (3.4 in), same sizes as the model figures
col = {2: "#72bcd5", 4: "#ef8a47", 8: "#1e466e"}   # same colour family as the other figures

src = sys.argv[1] if len(sys.argv) > 1 else "data/fig13/scalability_sweep.csv"
out = sys.argv[2] if len(sys.argv) > 2 else "out/fig13.pdf"
rows = list(csv.DictReader(open(src)))
synth = {(int(r["n_flow"]), int(r["n_in"])): r for r in rows if r["stage"] == "synth"}
routed = {int(r["n_flow"]): r for r in rows if r["stage"] == "routed"}
flows = sorted({k[0] for k in synth})

fig, (ax, bx) = plt.subplots(1, 2, figsize=(3.4, 1.3))
marks = {2: "o", 4: "s", 8: "^"}
for ni in (2, 4, 8):
    ys = [int(synth[(nf, ni)]["luts"]) / 1000 for nf in flows]
    ax.plot(flows, ys, marker=marks[ni], color=col[ni], markersize=2.5, linewidth=1.0, label=f"{ni}-to-1")
qm = [int(synth[(nf, 2)]["lutram"]) / 1000 for nf in flows]
ax.fill_between(flows, 0, qm, color="0.85", hatch="//", edgecolor="0.5", linewidth=0, label="queue memory (2-to-1)")
ax.set_xscale("log", base=2); ax.set_xticks(flows); ax.set_xticklabels([str(f) for f in flows])
ax.set_ylabel("LUTs (k)", labelpad=1); ax.set_ylim(0, 300); ax.tick_params(length=2, pad=1.5)
h, l = ax.get_legend_handles_labels(); ax.grid(alpha=0.3)
fig.legend(h[-1:] + h[:-1], l[-1:] + l[:-1], loc="upper center", ncol=4, frameon=False, bbox_to_anchor=(0.5, 1.0), handlelength=1.3, columnspacing=0.8, handletextpad=0.4, borderaxespad=0.0)   # one legend for both panels

pw_src = sys.argv[3] if len(sys.argv) > 3 else "data/fig13/scalability_power.csv"
pw = {(int(r["n_flow"]), int(r["n_in"])): float(r["dynamic_w"]) for r in csv.DictReader(open(pw_src)) if r["stage"] == "synth"}
for ni in (2, 4, 8):
    bx.plot(flows, [pw[(nf, ni)] for nf in flows], marker=marks[ni], color=col[ni], markersize=2.5, linewidth=1.0, label=f"{ni}-to-1")
bx.set_xscale("log", base=2); bx.set_xticks(flows); bx.set_xticklabels([str(f) for f in flows])
bx.set_ylabel("Dynamic power (W)", labelpad=1); bx.set_ylim(0, 4); bx.set_yticks([0, 1, 2, 3, 4]); bx.tick_params(length=2, pad=1.5)
bx.grid(alpha=0.3)
fig.subplots_adjust(left=0.1, right=0.985, bottom=0.2, top=0.84, wspace=0.22)   # explicit: legend and x label sit close to the panels
fig.text(0.5, 0.025, "Flows at the egress port", ha="center", va="bottom", fontsize=7)   # one x label for both panels
fig.savefig(out); print("wrote", out)
