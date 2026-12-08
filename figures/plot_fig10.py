#!/usr/bin/env python3
"""Capacity-change figure (single column): NIC A's throughput against time for several runs on one axis, with the
guarantee line, the event markers (link retrain, operator action), the congestion notes and the gap arrow.
   plot_capacity.py out.pdf --guarantee 44.8 --event 45,55 [--flow 0] [--xlim 25,90] [--ylim 18,60] <label>=<run_dir> [...]
     --event-text "link retrains\\nGen4$\\rightarrow$Gen3|operator\\nwrites $C_e$"   one text per event, '|'-separated
     --note "Gen4: egress\\nnot congested|Gen3: egress congested"                   left (before event 1) / right note
     --arrow LABEL        trace whose post-event level the gap arrow is drawn to (default: the label containing "DRR,")
     --width W --height H  inches (default 3.4 x 2.2)   --event-y F  top of the event texts as a fraction of the y range
Labels pick their colour by keyword: "measures" (D-DRR measured C_e, orange), "static C" (grey), "operator" (dark blue),
"DRR, static" / "DRR" (light blue). Palette = the paper's (plot_effects.py).
e.g. plot_capacity.py Figure/capacity_change.pdf --guarantee 44.8 --event 45,55 \\
       "D-DRR, switch measures $C_e$"=out/fig10/ddrr_measured "D-DRR, static $C_e$"=out/fig10/ddrr_static \\
       "DRR, static weights (A = 0.42)"=out/fig10/drr_static "D-DRR, operator sets $C_e$"=out/fig10/ddrr_operator"""
import sys, csv, os, statistics
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
plt.rcParams.update({"font.size": 7, "axes.labelsize": 7.5, "xtick.labelsize": 6.5, "ytick.labelsize": 6.5, "legend.fontsize": 6.5,
                     "mathtext.fontset": "dejavusans"})
GUAR = "#e76254"
def colour(label):
    l = label.lower()
    if "measure" in l: return "#ef8a47", 1.5, 4
    if "operator" in l or "host" in l: return "#1e466e", 0.9, 3
    if "static c" in l or "static $c" in l: return "#9a9a9a", 0.9, 2
    return "#72bcd5", 1.1, 3                                     # DRR, static weights
def main(argv):
    out = argv[0]; g = None; ev = []; flow = 0; runs = []; i = 1; xlim = (25, 90); ylim = (18, 60); W, H = 3.4, 2.2
    evtext = ["link retrains\nGen4$\\rightarrow$Gen3", "operator\nwrites $C_e$"]; notes = ["Gen4: egress\nnot congested", "Gen3: egress congested"]; arrow_lab = None; evy = 1.0
    while i < len(argv):
        a = argv[i]
        if a == "--guarantee": g = float(argv[i + 1]); i += 2
        elif a == "--event": ev = [float(x) for x in argv[i + 1].split(",")]; i += 2
        elif a == "--flow": flow = int(argv[i + 1]); i += 2
        elif a == "--xlim": xlim = tuple(float(x) for x in argv[i + 1].split(",")); i += 2
        elif a == "--ylim": ylim = tuple(float(x) for x in argv[i + 1].split(",")); i += 2
        elif a == "--event-text": evtext = argv[i + 1].replace("\\n", "\n").split("|"); i += 2
        elif a == "--note": notes = argv[i + 1].replace("\\n", "\n").split("|"); i += 2
        elif a == "--arrow": arrow_lab = argv[i + 1]; i += 2
        elif a == "--event-y": evy = float(argv[i + 1]); i += 2                 # top of the event text, fraction of the y range (default 1 = top)
        elif a == "--width": W = float(argv[i + 1]); i += 2
        elif a == "--height": H = float(argv[i + 1]); i += 2
        else: runs.append(a.rsplit("=", 1)); i += 1       # label may contain "=" (A = 0.42); the run dir may not
    fig, ax = plt.subplots(figsize=(W, H))
    series = {}
    for label, d in runs:
        rows = list(csv.DictReader(open(os.path.join(d, "counters.csv"))))
        x = [float(r["t"]) for r in rows]; y = [float(r[f"gbps{flow}"]) for r in rows]; series[label] = (x, y)
        c, lw, z = colour(label); ax.plot(x, y, color=c, lw=lw, label=label, zorder=z, solid_capstyle="round")
    if g is not None:
        ax.axhline(g, color=GUAR, lw=0.7, ls="--", zorder=1)
        ax.text(xlim[0] + 0.6, g - 0.8, f"NIC guarantee\n({g:g} Gb/s)", ha="left", va="top", fontsize=6.5, color=GUAR, linespacing=1.1)
    ytop = ylim[1]
    for k, x0 in enumerate(ev):
        ax.axvline(x0, color="0.55", lw=0.6, zorder=1)
        if k < len(evtext):
            ha = "left"; dx = 0.6                                       # texts to the right of their line (the band above the post-event traces is empty)
            ax.text(x0 + dx, ylim[0] + evy * (ylim[1] - ylim[0]) - 0.3, evtext[k], ha=ha, va="top", fontsize=6.2, color="0.3", linespacing=1.1)
    if ev and notes:
        if notes[0]: ax.text(xlim[0] + (ev[0] - xlim[0]) / 2, ylim[0] + 0.22 * (ylim[1] - ylim[0]), notes[0], ha="center", va="center", fontsize=6.2, color="0.3", linespacing=1.1)
        if len(notes) > 1: ax.text(ev[-1] + 1.5, ylim[0] + 0.15 * (ylim[1] - ylim[0]), notes[1], ha="left", va="center", fontsize=6.2, color="0.3")
    # gap arrow: guarantee -> the DRR trace's level over the last 10 s
    if g is not None and ev:
        lab = arrow_lab or next((l for l in series if l.lower().startswith("drr")), None)
        if lab:
            x, y = series[lab]; post = [v for t, v in zip(x, y) if xlim[1] - 10 <= t <= xlim[1]]   # inside the plotted range only (the sampler runs on after the clients stop)
            if post:
                lvl = statistics.mean(post); xa = xlim[1] - 3             # arrow near the right edge, label to its left
                ax.annotate("", (xa, lvl + 0.4), (xa, g - 0.3), arrowprops=dict(arrowstyle="<->", lw=0.6, color="k", shrinkA=0, shrinkB=0), zorder=5)
                ax.text(xa - 0.8, (lvl + g) / 2, f"$-${g - lvl:.0f} Gb/s", ha="right", va="center", fontsize=6.5)
    ax.set_xlim(*xlim); ax.set_ylim(*ylim)
    ax.set_xlabel("Time (s)", labelpad=1.5); ax.set_ylabel("NIC (Gb/s)", labelpad=1.5)
    ax.grid(axis="y", alpha=0.3, lw=0.4); ax.tick_params(length=2, pad=1.5)
    for s in ("top", "right"): ax.spines[s].set_visible(False)
    hs, ls = ax.get_legend_handles_labels()
    order = sorted(range(len(ls)), key=lambda k: (0 if "measure" in ls[k].lower() else 1 if "static c" in ls[k].lower() or "static $c" in ls[k].lower() else 2 if ls[k].lower().startswith("drr") else 3))
    fig.legend([hs[k] for k in order], [ls[k] for k in order], loc="upper center", bbox_to_anchor=(0.54, 1.0), ncol=2, frameon=False,
               handlelength=1.6, columnspacing=1.0, handletextpad=0.5, borderaxespad=0.0, labelspacing=0.3)
    fig.subplots_adjust(left=0.115, right=0.985, bottom=0.37 / H, top=1 - 0.36 / H)   # fixed margins in inches (legend 2 rows on top)
    fig.savefig(out); print("wrote", out)
if __name__ == "__main__": main(sys.argv[1:])
