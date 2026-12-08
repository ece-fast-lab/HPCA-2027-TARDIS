#!/usr/bin/env python3
"""One effect at a time, across switch levels and endpoint placements (model tree_effect / HE runs).
Panels: mixed TLP sizes (24 steady flows), bursty (8 of 24), guaranteed (6 of 24 at 8 %, measured after 12 more join).
Groups: 1 switch; 2 levels; 3 levels. Boxes (right panel: bars = mean, error bar = min..max) = distribution over flows and windows of a flow's share of the root link relative to its target
(the guarantee in the right panel). Input: concatenated TARDIS_TENANT_CSV dumps (data/fig14/shares.csv)."""
import sys, csv, statistics
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import Patch
plt.rcParams.update({"font.size": 10, "axes.labelsize": 11, "xtick.labelsize": 8, "ytick.labelsize": 9.5})
src = sys.argv[1] if len(sys.argv) > 1 else "data/fig14/shares.csv"
out = sys.argv[2] if len(sys.argv) > 2 else "out/fig14.pdf"
E0 = int(sys.argv[3]) if len(sys.argv) > 3 else 350; WIN = int(sys.argv[4]) if len(sys.argv) > 4 else 25; WINB = int(sys.argv[5]) if len(sys.argv) > 5 else 50
SINGLE = len(sys.argv) > 6 and sys.argv[6] == "single"                                   # single-column layout (3.4 in wide)
if SINGLE: plt.rcParams.update({"font.size": 7.5, "axes.labelsize": 8, "xtick.labelsize": 7, "ytick.labelsize": 7})
runs = {}; cur = None
for r in csv.reader(open(src)):
    if not r: continue
    if r[0] == "name": cur = {"epochs": []}; runs[r[1]] = cur
    elif r[0] == "target": cur["target"] = [float(v) for v in r[1:]]
    else: cur["epochs"].append([float(v) for v in r[1:]])
def samples(run, idx, win, denom=None):
    ep = run["epochs"][E0:]; out = []
    for w0 in range(0, len(ep) - win + 1, win):
        blk = ep[w0:w0 + win]; out += [sum(e[i] for e in blk) / win / (denom if denom else run["target"][i]) for i in idx]
    return out
groups = [("L1 spread", "1 switch"), ("L2 spread", "2 levels"), ("L3 spread", "3 levels")]
col = {"RR": "#aadce0", "DRR": "#72bcd5", "ADRR": "#ffe6b7", "DRRt": "#528fad", "DDRR": "#ef8a47"}
lab = {"RR": "RR", "DRR": "DRR", "ADRR": "A-DRR", "DRRt": "DRR, tuned weights", "DDRR": "D-DRR"}
panels = [("Mixed TLP sizes (24 steady flows)", "sizes", range(24), WIN, ["RR", "DRR", "ADRR"], None),
          ("Bursty flows (8 of 24), all 24 shown", "bursty", range(24), WINB, ["RR", "DRR", "ADRR"], None),
          ("Guaranteed (6 of 24), after 12 join", "guar", range(6), WIN, ["RR", "DRR", "DRRt", "DDRR"], 0.01)]   # denom 0.01: the guaranteed flows' share in % of the root link (guarantee = 8 %)
LW = 0.35 if SINGLE else 0.8                                                                 # box / bar edge width
fig, axes = plt.subplots(1, 3, figsize=(3.4, 1.9) if SINGLE else (7.4, 2.9), gridspec_kw={"width_ratios": [1, 1, 1.3]})
if SINGLE: axes[1].sharey(axes[0]); axes[1].tick_params(labelleft=False)                  # left two panels share the y axis; the guarantee panel keeps its own
for ax, (title, eff, idx, win, sch, denom) in zip(axes, panels):
    data, pos, cols = [], [], []; step = len(sch) + 1
    for gi, (gkey, glab) in enumerate(groups):
        for j, k in enumerate(sch):
            data.append(samples(runs[f"HE {eff} {gkey} {k}"], idx, win, denom)); pos.append(gi * step + j); cols.append(col[k])
    YMAX = 12.0 if eff == "guar" else 1.6; maxes = [max(d) for d in data]; clipped = [m > YMAX - 0.06 for m in maxes]
    data = [[min(v, YMAX - 0.06) for v in d] for d in data]                                # clip so no whisker leaves the axes
    if eff == "guar":                                                                        # bars: mean over the guaranteed flows and windows, error bar = min..max
        means = [statistics.mean(d) for d in data]
        ax.bar(pos, means, 0.75, color=cols, edgecolor="k", linewidth=LW, zorder=3,
               yerr=[[m - min(d) for m, d in zip(means, data)], [max(d) - m for m, d in zip(means, data)]], capsize=0.9 if SINGLE else 2, error_kw={"linewidth": 0.4 if SINGLE else 0.7, "zorder": 4})
        clipped = [False] * len(data)
        bp = None
    else:
      bp = ax.boxplot(data, positions=pos, widths=0.75, patch_artist=True, whis=(0, 100), showfliers=False, medianprops={"color": "k", "linewidth": 1.4})
      for patch, c in zip(bp["boxes"], cols): patch.set_facecolor(c); patch.set_alpha(0.9); patch.set_edgecolor("k"); patch.set_linewidth(LW)
      for w in bp["whiskers"] + bp["caps"]: w.set_linewidth(LW)
      for m in bp["medians"]: m.set_linewidth(0.6 if SINGLE else 1.0)
      for i, (patch, d, c) in enumerate(zip(bp["boxes"], data, cols)):                     # flat boxes: one thin bar, no separate median
        lo, hi = min(d), max(d)
        if hi - lo < 0.03:
            mid = statistics.median(d); ax.bar(pos[i], 0.04, 0.75, bottom=mid - 0.02, color=c, edgecolor="k", linewidth=LW, zorder=3)
            bp["medians"][i].set_linewidth(0)
    if eff == "bursty":                                                                      # mark where the 8 bursty flows sit inside the 24-flow box
        for i, (gkey, _) in enumerate(groups):
            for j, k in enumerate(sch):
                pts = [statistics.median(samples(runs[f"HE bursty {gkey} {k}"], [f], win)) for f in range(8)]   # one circle per bursty flow (median over windows)
                ax.plot([i * step + j + ((n % 4) - 1.5) * 0.12 for n in range(len(pts))], [min(v, YMAX - 0.06) for v in pts], "o", markerfacecolor="none", markeredgecolor="#e76254", markersize=0.8 if SINGLE else 1.6, markeredgewidth=0.35 if SINGLE else 0.6, alpha=0.9, zorder=4)
        ax.plot([], [], ".", color="k", markersize=5, label="bursty flows")
    for i, cl in enumerate(clipped):
        if cl:
            ax.plot(pos[i], YMAX - 0.03, marker="^", color="k", markersize=1.4 if SINGLE else 3, zorder=4)
            ax.text(pos[i] + 0.45, YMAX - 0.02, f"{maxes[i]:.1f}", fontsize=5 if SINGLE else 6.5, ha="left", va="top", color="0.2")   # the clipped maximum
    if eff == "guar":
        ax.axhline(8.0, color="#e76254", linewidth=0.8, linestyle="--", zorder=0); ax.set_yticks([0, 4, 8]); ax.text(-0.9, 8.3, "guarantee", fontsize=5.5 if SINGLE else 7, color="#e76254", ha="left", va="bottom")
    else: ax.axhline(1.0, color="0.4", linewidth=0.9, linestyle="--", zorder=0)
    mid = (len(sch) - 1) / 2; ax.set_xticks([gi * step + mid for gi in range(len(groups))]); ax.set_xticklabels([g[1] for g in groups])
    if SINGLE: title = {"sizes": "Mixed TLP sizes", "bursty": "Bursty (8 of 24)", "guar": "Guaranteed (6 of 24)"}[eff]
    ax.set_title(title, fontsize=6.5 if SINGLE else 9, pad=3 if SINGLE else 6); ax.grid(axis="y", alpha=0.3); ax.set_xlim(-1, len(groups) * step - 1); ax.set_ylim(0, YMAX)
    if SINGLE: ax.set_xticklabels(["1", "2", "3"]); ax.tick_params(length=2, pad=1.5)
axes[0].set_ylabel("Measured / Target", labelpad=1 if SINGLE else None); axes[2].set_ylabel("Guaranteed flow's share (%)", labelpad=1 if SINGLE else None, fontsize=6.5 if SINGLE else None)
from matplotlib.lines import Line2D
hs = {k: Patch(color=col[k], label=lab[k]) for k in col}; hs["dots"] = Line2D([], [], marker="o", markerfacecolor="none", markeredgecolor="#e76254", linestyle="", markersize=3 if SINGLE else 4, label="bursty flows")
order = ("RR", "DRR", "DRRt", "ADRR", "DDRR", "dots") if SINGLE else ("RR", "DRR", "ADRR", "DRRt", "DDRR", "dots")   # single column: one row
fig.legend(handles=[hs[k] for k in order], loc="upper center", ncol=6, frameon=False, fontsize=6 if SINGLE else 8.5, bbox_to_anchor=(0.5, 1.0 if SINGLE else 1.03), handlelength=0.9 if SINGLE else 1.2, columnspacing=0.55 if SINGLE else 1.0, handletextpad=0.35 if SINGLE else 0.5, borderaxespad=0.1)
if SINGLE:                                                                                   # explicit layout: narrow gap between the two shared-y panels, wide gap only before the guarantee panel
    L, G12, G23, R, B, T = 0.118, 0.022, 0.078, 0.01, 0.15, 0.85
    w = (1 - L - G12 - G23 - R) / 3.3
    for ax, x0, wi in zip(axes, (L, L + w + G12, L + 2 * w + G12 + G23), (w, w, 1.3 * w)): ax.set_position([x0, B, wi, T - B])
    fig.text(0.5, 0.018, "Switch levels (1 = one switch)", ha="center", va="bottom", fontsize=7.5)
else:
    fig.tight_layout(rect=[0, 0, 1, 0.92])
fig.savefig(out); print("wrote", out)
