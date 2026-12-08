#!/usr/bin/env python3
"""Plots of the hardware figures from the results.txt written by the figure scripts.
   plot_hw.py fig7|fig8|fig9|fig11 <data_dir> <out.pdf>
Every line of results.txt is one run: 'key=value ...' tags followed by the values of sw/exp/summarize.py.
Colours follow the paper: SSD blue, NIC orange. Each plot also prints its values as a table."""
import math
import sys, os, re
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D
from matplotlib import font_manager

INK, SUB, GRID = "#222222", "#6b6b6b", "#e8e8e8"
SSD, NIC = "#72bcd5", "#f7aa58"                 # devices
BF2, TAR = "#376795", "#ef8a47"                 # BlueField-2 / TARDIS
_have = {f.name for f in font_manager.fontManager.ttflist}
plt.rcParams.update({
    "font.family": "sans-serif", "font.sans-serif": [f for f in ("Liberation Sans", "Arial", "Helvetica") if f in _have] + ["DejaVu Sans"],
    "font.size": 8, "axes.labelsize": 8.5, "axes.titlesize": 8.5, "xtick.labelsize": 7.5, "ytick.labelsize": 7.5, "legend.fontsize": 7.5,
    "text.color": INK, "axes.labelcolor": INK, "xtick.color": INK, "ytick.color": INK, "axes.edgecolor": "#444444", "axes.linewidth": 0.6,
    "axes.spines.top": False, "axes.spines.right": False, "axes.grid": True, "axes.grid.axis": "y", "grid.color": GRID, "grid.linewidth": 0.6,
    "axes.axisbelow": True, "xtick.major.width": 0.6, "ytick.major.width": 0.6, "xtick.major.size": 2.5, "ytick.major.size": 2.5,
    "legend.frameon": False, "legend.handlelength": 1.4, "legend.columnspacing": 1.4, "lines.solid_capstyle": "round", "pdf.fonttype": 42})
CAP = 118.0          # Gb/s: payload capacity of the Gen4 x8 upstream link with 512 B TLPs (dashed line in the paper)

def panel(ax, text): ax.set_title(text, loc="left", pad=6, color=INK)
def top_legend(ax, handles=None, ncol=4, **kw):
    a = dict(loc="lower right", bbox_to_anchor=(1.0, 1.0), ncol=ncol, borderaxespad=0.2); a.update(kw)
    return ax.legend(handles=handles, **a) if handles else ax.legend(**a)
_narrow = next((f for f in ("Liberation Sans Narrow", "Arial Narrow") if f in _have), None)
NARROW = {"fontfamily": _narrow} if _narrow else {}          # for crowded tick labels
def kilo(n): return "%dK" % (n // 1024) if n >= 1024 else str(n)

def load(d):
    rows = []
    p = os.path.join(d, "results.txt")
    if not os.path.exists(p): sys.exit(f"{p} not found: run the figure script with --live first")
    for line in open(p):
        r = dict(kv.split("=", 1) for kv in line.split() if "=" in kv)
        for k, v in r.items():
            try: r[k] = float(v)
            except ValueError: pass
        if r: rows.append(r)
    return rows
def sel(rows, **kw): return [r for r in rows if all(r.get(k) == v for k, v in kw.items())]
def one(rows, key, default=float("nan"), **kw):
    s = [r for r in sel(rows, **kw) if key in r]
    return s[-1][key] if s else default
def save(fig, out):
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True); fig.savefig(out, bbox_inches="tight", pad_inches=0.02); print("wrote", out)

# ---------------------------------------------------------------- Figure 7
def lat_table(path):
    """size -> (p50, p99) from a perftest latency log run with -a."""
    t = {}
    if not os.path.exists(path): return t
    on = False
    for line in open(path, errors="replace"):
        if "#bytes" in line and "t_avg" in line: on = True; continue
        f = line.split()
        if on and len(f) >= 9 and f[0].isdigit() and f[1].isdigit(): t[int(f[0])] = (float(f[4]), float(f[7]))
    return t

def fig7(d, out):
    rows = load(d); names = {"bf2": "BlueField-2", "tardis": "TARDIS (RR)"}; col = {"bf2": BF2, "tardis": TAR}
    sizes = sorted({int(r["size"]) for r in sel(rows, part="bw")})
    fig, (a, b) = plt.subplots(1, 2, figsize=(7.2, 2.35), gridspec_kw={"wspace": 0.24})
    w = 0.37
    for i, dev in enumerate(("bf2", "tardis")):
        y = [one(rows, "nic_gbps", part="bw", dev=dev, size=float(s)) for s in sizes]
        a.bar([x + (i - 0.5) * (w + 0.04) for x in range(len(sizes))], y, w, color=col[dev], label=names[dev])
    a.set_xticks(range(len(sizes))); a.set_xticklabels(sizes, **NARROW); a.tick_params(axis="x", length=0); a.set_ylim(0, 100)
    a.set_xlabel("RDMA message size (B)"); a.set_ylabel("Write goodput (Gb/s)"); a.legend(loc="upper left", ncol=1); panel(a, "(a) RDMA write goodput")
    print("\nFigure 7(a): RDMA write goodput (Gb/s)\n%8s %12s %12s %8s" % ("size", "BlueField-2", "TARDIS", "diff %"))
    for s in sizes:
        x, y = (one(rows, "nic_gbps", part="bw", dev=dv, size=float(s)) for dv in ("bf2", "tardis"))
        print("%8d %12.2f %12.2f %8.1f" % (s, x, y, 100 * abs(y - x) / x if x else float("nan")))
    lat = {dev: lat_table(os.path.join(d, f"lat_{dev}.log")) for dev in ("bf2", "tardis")}
    ls = [s for s in sorted(set(lat["bf2"]) | set(lat["tardis"])) if s <= 65536]
    for dev in ("bf2", "tardis"):
        xs = [s for s in ls if s in lat[dev]]
        b.plot(xs, [lat[dev][s][1] for s in xs], color=col[dev], lw=1.3, ls=(0, (3, 1.6)), marker="^", ms=3.6, mfc="white", mew=0.9)
        b.plot(xs, [lat[dev][s][0] for s in xs], color=col[dev], lw=1.5, marker="o", ms=3.2)
    b.set_xscale("log", base=2); b.set_xticks(ls[::2]); b.set_xticklabels([kilo(s) for s in ls[::2]]); b.minorticks_off(); b.set_ylim(bottom=0)
    b.set_xlabel("RDMA message size (B)"); b.set_ylabel("Read latency (µs)"); b.grid(axis="x", visible=False); panel(b, "(b) RDMA read latency")
    b.legend(loc="upper left", ncol=2, handles=[Line2D([], [], color=BF2, lw=1.5, label="BlueField-2"), Line2D([], [], color=TAR, lw=1.5, label="TARDIS (RR)"),
                   Line2D([], [], color=SUB, lw=1.5, marker="o", ms=3.2, label="p50"),
                   Line2D([], [], color=SUB, lw=1.3, ls=(0, (3, 1.6)), marker="^", ms=3.6, mfc="white", mew=0.9, label="p99")])
    print("\nFigure 7(b): RDMA read latency (us)\n%8s %10s %10s %10s %10s %14s" % ("size", "BF2 p50", "TARDIS p50", "BF2 p99", "TARDIS p99", "p99 lower by %"))
    for s in ls:
        x, y = lat["bf2"].get(s), lat["tardis"].get(s)
        if x and y: print("%8d %10.2f %10.2f %10.2f %10.2f %14.1f" % (s, x[0], y[0], x[1], y[1], 100 * (x[1] - y[1]) / x[1]))
    save(fig, out)

# ---------------------------------------------------------------- Figures 5(b) and 8
def fair(nic_solo, ssd_solo, nic, ssd):
    """Max-min fair split of the throughput a co-run carried: each flow's reference is half of the total, or its solo
    throughput if that is lower, in which case the other flow's reference is the remainder.
    Returns (deviation in %, the larger of the two flows'; SSD reference; NIC reference)."""
    tot = nic + ssd
    if nic_solo <= ssd_solo: rn = min(nic_solo, tot / 2); rs = min(ssd_solo, tot - rn)
    else:                    rs = min(ssd_solo, tot / 2); rn = min(nic_solo, tot - rs)
    dev = [100 * abs(got - ref) / ref for ref, got in ((rn, nic), (rs, ssd)) if ref > 0]
    return (max(dev) if dev else float("nan")), rs, rn

def fig8(d, out):
    rows = load(d); label = {"rr": "RR", "drr": "DRR", "adrr": "A-DRR", "bf2": "BF2"}
    bf2 = []
    if os.path.exists(os.path.join(d, "bf2.txt")):          # BlueField-2 runs (bf2_dma.sh): its DOCA-DMA flow is "ssd_gbps"
        for line in open(os.path.join(d, "bf2.txt")):
            r = dict(kv.split("=", 1) for kv in line.split() if "=" in kv)
            if r: bf2.append({k: (float(v) if k != "case" else v) for k, v in r.items()})
    dma_solo = one(bf2, "ssd_gbps", case="bf2_dma_only")
    sizes = sorted({int(r["size"]) for r in rows if "size" in r})
    cases = [c for c in ("rr", "drr", "adrr") if sel(rows, case=c)]
    ssd_solo = one(rows, "ssd_gbps", case="ssd_only")
    wide = len(cases) > 1; fig, ax = plt.subplots(figsize=((9.0 if bf2 else 7.6) if wide else (5.2 if bf2 else 4.6), 2.5))
    bw, x, ticks, groups = 0.72, 0.0, [(0.0, "SSD\nonly")], []
    ax.bar(x, ssd_solo, bw, color=SSD)
    print("\nSSD only: %.1f Gb/s. deviation: from the max-min fair split of the carried total" % ssd_solo)
    if bf2: print("BlueField-2 (BF2): the SSD column is its DOCA-DMA flow (alone: %.1f Gb/s); its NIC alone: %s Gb/s" % (
        dma_solo, ", ".join("%d B %.1f" % (s, one(bf2, "nic_gbps", case="bf2_nic_only", size=float(s))) for s in sizes)))
    print("%6s %9s | %-7s %8s %8s %8s %11s" % ("size", "NIC only", "policy", "SSD", "NIC", "total", "deviation %"))
    x += 1.55
    for s in sizes:
        g0 = x; nic_solo = one(rows, "nic_gbps", case="nic_only", size=float(s))
        ax.bar(x, nic_solo, bw, color=NIC); ticks.append((x, "NIC\nonly")); x += 1
        for c in cases + (["bf2"] if sel(bf2, case="bf2", size=float(s)) else []):
            src = bf2 if c == "bf2" else rows
            kw = dict(case=c, size=float(s))
            ssd, nic = one(src, "ssd_gbps", **kw), one(src, "nic_gbps", **kw)
            ax.bar(x, ssd, bw, color=SSD); ax.bar(x, nic, bw, bottom=ssd, color=NIC)
            ax.hlines(ssd, x - bw / 2, x + bw / 2, color="white", lw=1.0)
            dv = float("nan")
            # the BlueField-2's reference uses its own solo runs (DOCA-DMA alone, its NIC alone at this size)
            ns, ss = (one(bf2, "nic_gbps", case="bf2_nic_only", size=float(s)), dma_solo) if c == "bf2" else (nic_solo, ssd_solo)
            if ns == ns and ss == ss:
                dv, rs, _ = fair(ns, ss, nic, ssd)
                ax.hlines(rs, x - bw / 2 - 0.07, x + bw / 2 + 0.07, color=INK, lw=1.2, zorder=4)
                ax.text(x, ssd + nic + 1.5 if ssd + nic < CAP - 9 else CAP + 1.5, "%.0f%%" % dv, ha="center", va="bottom", fontsize=7,
                        color=INK if dv >= 5 else SUB, fontweight="bold" if dv >= 5 else "normal")
            print("%6d %9.1f | %-7s %8.1f %8.1f %8.1f %11s" % (s, nic_solo, label[c], ssd, nic, ssd + nic, "%.1f" % dv if dv == dv else "-"))
            ticks.append((x, label[c])); x += 1
        ax.axvspan(g0 - 0.55, x - 0.45, color="#f5f5f3", lw=0, zorder=0)
        groups.append((g0 - 0.55, x - 0.45, f"{s} B")); x += 0.55
    ax.axhline(CAP, color=SUB, ls=(0, (4, 2.5)), lw=0.8, zorder=1)
    ax.text(-0.42, CAP + 1.5, "link\ncapacity", ha="left", va="bottom", fontsize=6.5, color=SUB, linespacing=0.95)
    ax.set_xticks([t for t, _ in ticks]); ax.set_xticklabels([l for _, l in ticks], fontsize=7.3, **NARROW, linespacing=0.95); ax.tick_params(axis="x", length=0)
    tr = ax.get_xaxis_transform()
    for x0, x1, gl in groups:
        ax.plot([x0 + 0.1, x1 - 0.1], [-0.2, -0.2], color="#9a9a9a", lw=0.7, transform=tr, clip_on=False)
        ax.text((x0 + x1) / 2, -0.225, gl, ha="center", va="top", transform=tr, fontsize=8)
    ax.set_xlabel("NIC message size", labelpad=27); ax.set_ylabel("Throughput (Gb/s)"); ax.set_ylim(0, 138); ax.set_xlim(-0.65, x - 0.9)
    ax.set_yticks(range(0, 121, 20))
    top_legend(ax, [plt.Rectangle((0, 0), 1, 1, color=SSD, label="SSD (BF2: DOCA-DMA)" if bf2 else "SSD"), plt.Rectangle((0, 0), 1, 1, color=NIC, label="NIC"),
                    Line2D([], [], color=INK, lw=1.2, label="fair split (number above a bar: deviation from it)" if wide else "fair split (number: deviation)")], ncol=3)
    save(fig, out)

# ---------------------------------------------------------------- Figure 9
def fig9(d, out):
    rows = load(d)
    fig, (a, b) = plt.subplots(1, 2, figsize=(7.2, 2.35), gridspec_kw={"wspace": 0.24})
    ra = sorted(sel(rows, part="a"), key=lambda r: r["ratio"]); w = 0.37
    print("\nFigure 9(a): A-DRR weighted partition\n%10s %10s %10s %10s %14s" % ("NIC:SSD", "NIC Gb/s", "SSD Gb/s", "total", "measured ratio"))
    for i, r in enumerate(ra):
        n, s = r.get("nic_gbps", 0.0), r.get("ssd_gbps", 0.0)
        a.bar(i - (w + 0.04) / 2, n, w, color=NIC, label="NIC" if i == 0 else None); a.bar(i + (w + 0.04) / 2, s, w, color=SSD, label="SSD" if i == 0 else None)
        a.text(i, max(n, s) + 2.5, "%.2f : 1" % (n / s if s else float("nan")), ha="center", va="bottom", fontsize=7, color=INK)
        print("%8d:1 %10.1f %10.1f %10.1f %14.2f" % (r["ratio"], n, s, n + s, n / s if s else float("nan")))
    a.set_xticks(range(len(ra))); a.set_xticklabels(["%d : 1" % r["ratio"] for r in ra]); a.tick_params(axis="x", length=0); a.set_ylim(0, 125)
    a.set_yticks(range(0, 121, 20)); a.set_xlabel("Programmed weights (NIC : SSD)"); a.set_ylabel("Throughput (Gb/s)")
    a.legend(loc="upper left", ncol=2, title="number: measured NIC : SSD", title_fontsize=7, alignment="left") if matplotlib.__version__ >= "3.6" else a.legend(loc="upper left", ncol=2, title="number: measured NIC : SSD", title_fontsize=7); panel(a, "(a) Weighted partition, A-DRR")
    rb = sorted(sel(rows, part="b"), key=lambda r: r["rate"])
    if rb:
        gn, gs = rb[0].get("g_nic", 22500) * 0.0032, rb[0].get("g_ssd", 10000) * 0.0032        # DW per 10 us epoch -> Gb/s
        xs = [r["rate"] for r in rb]
        b.axhline(gn, color=NIC, ls=(0, (4, 2.5)), lw=1.0); b.axhline(gs, color=SSD, ls=(0, (4, 2.5)), lw=1.0)
        b.text(xs[-1], gn - 2.5, "NIC guarantee, %.0f Gb/s" % gn, ha="right", va="top", fontsize=7, color=SUB)
        b.text(xs[-1], gs - 2.5, "SSD guarantee, %.0f Gb/s" % gs, ha="right", va="top", fontsize=7, color=SUB)
        b.plot(xs, [r.get("nic_gbps", float("nan")) for r in rb], color=NIC, lw=1.6, marker="o", ms=3.8, label="NIC")
        b.plot(xs, [r.get("ssd_gbps", 0.0) for r in rb], color=SSD, lw=1.6, marker="s", ms=3.6, label="SSD")
        b.set_xticks(xs); b.set_xticklabels(["%d" % v for v in xs]); b.set_ylim(0, 110); b.set_yticks(range(0, 101, 20))
        print("\nFigure 9(b): D-DRR guarantees, NIC %.0f Gb/s, SSD %.0f Gb/s\n%14s %10s %10s %s" % (gn, gs, "fio limit Gb/s", "NIC Gb/s", "SSD Gb/s", "NIC >= guarantee"))
        for r in rb: print("%14d %10.1f %10.1f %s" % (r["rate"], r.get("nic_gbps", float("nan")), r.get("ssd_gbps", 0.0), "yes" if r.get("nic_gbps", 0) >= gn else "NO"))
    b.set_xlabel("fio rate limit (Gb/s)"); b.set_ylabel("Throughput (Gb/s)"); b.legend(loc="center left", bbox_to_anchor=(0.02, 0.5)); panel(b, "(b) Minimum guarantee, D-DRR")
    save(fig, out)

# ---------------------------------------------------------------- Figure 11
# One column wide in the paper, so the figure is small and the type large. Colours as in the paper: RR in the blues,
# TARDIS D-DRR in the warm colours, DRR in greens; p99 solid in the dark shade, the average dashed in the light shade.
# (p99.9 is in results.txt and in the printed table; it is not drawn.)
F11_POL = (("rr",   "RR",    ("#72bcd5", "#1e466e"), "^"),
           ("drr",  "DRR",   ("#a3d9a5", "#2c6e1e"), "s"),
           ("adrr", "A-DRR", ("#c9b3e6", "#6a3d9a"), "D"),          # drawn only when results.txt has A-DRR points
           ("ddrr", "D-DRR", ("#ffd06f", "#e76254"), "o"))
F11_MET = (("lat_p99", "p99", 1, "-"), ("lat_avg", "avg", 0, (0, (2.2, 1.2))))      # metric, label, shade, line style
F11_RC = {"font.family": "sans-serif", "font.sans-serif": ["DejaVu Sans"], "font.size": 13, "axes.labelsize": 13, "xtick.labelsize": 13, "ytick.labelsize": 13,
          "axes.linewidth": 0.8, "xtick.major.width": 0.8, "ytick.major.width": 0.8, "xtick.major.size": 3, "ytick.major.size": 3, "axes.spines.top": True,
          "axes.spines.right": True, "axes.edgecolor": "black", "text.color": "black", "axes.labelcolor": "black", "xtick.color": "black", "ytick.color": "black",
          "pdf.fonttype": 42, "ps.fonttype": 42}
def fig11_series(rows, e, c):
    """Points of one policy by achieved fio throughput (GB/s). The point without fio is common to all policies."""
    loaded = [r for r in sel(rows, exp=e) if r.get("bulk") and "lat_avg" in r]
    own = [r for r in loaded if r.get("case") == c and r.get("rate") != 0]
    pts = ([r for r in loaded if r.get("rate") == 0][-1:] + own) if own else []
    return [(r["ssd_gbps"] / 8, r) for r in pts]              # in the order of the offered load
def fig11_panel(ax, rows, e):
    from matplotlib import ticker
    top, low = 0.0, 1e9
    for m, ml, mi, ls in F11_MET:                             # metric by metric: one legend row per metric
        for k, (c, nm, cols, mk) in enumerate(F11_POL):
            pts = fig11_series(rows, e, c)
            if not pts: continue
            ax.plot([x for x, _ in pts], [r[m] for _, r in pts], color=cols[mi], marker=mk, markersize=6, linewidth=2.4, linestyle=ls,
                    label=f"{nm} {ml}", zorder=3 + 0.1 * k, clip_on=False)
            top = max([top] + [r[m] for _, r in pts]); low = min([low] + [r[m] for _, r in pts])
    ax.set_xlabel("FIO throughput (GB/s)", labelpad=2); ax.set_ylabel(f"{e.split('_')[0].capitalize()} latency (µs)", labelpad=2)
    ax.grid(True, linestyle=":", linewidth=0.6); ax.set_xlim(0, 7.5)
    bottom = max(0, math.floor(low - 0.3))                    # the y-axis starts at the integer below the lowest point, not at 0
    ax.set_ylim(bottom, next(t for t in (4, 5, 6, 8, 10, 12, 16, 20, 24, 32, 40, 60, 80, 120, 1e9) if t >= top * 1.03))
    ax.yaxis.set_major_locator(ticker.MaxNLocator(nbins=5, integer=True)); ax.xaxis.set_major_locator(ticker.MultipleLocator(2))
    ax.tick_params(direction="in", top=True, right=True, which="both", pad=3)
def fig11(d, out):
    rows = load(d)
    exps = [e for e in ("write_lat", "read_lat") if any(r.get("bulk") and r.get("rate") for r in sel(rows, exp=e))]
    if not exps: sys.exit("no Figure 11 points in " + d)
    for e in exps:
        print("\nFigure 11, 64 B RDMA %s latency (us); the NIC also carries bulk RDMA writes\n%-12s %9s %9s %9s %7s %7s %7s"
              % (e.split("_")[0], "policy", "fio limit", "fio MB/s", "NIC Gb/s", "avg", "p99", "p99.9"))
        for r in [r for r in sel(rows, exp=e, bulk=0.0) if "lat_avg" in r][-1:]:
            print("%-12s %9s %9s %9s %7.2f %7.2f %7.2f" % ("probe alone", "-", "-", "-", r["lat_avg"], r["lat_p99"], r["lat_p999"]))
        for c, nm, _, _ in F11_POL:
            for x, r in fig11_series(rows, e, c):
                rate = r["rate"] if r["rate"] == "max" else "%d" % r["rate"]
                print("%-12s %9s %9.0f %9.1f %7.2f %7.2f %7.2f%s" % (nm, rate, x * 1000, r["nic_bulk_gbps"], r["lat_avg"], r["lat_p99"], r["lat_p999"],
                      "   (" + r["WARNING"] + ")" if "WARNING" in r else ""))
    with plt.rc_context(F11_RC):
        fig, axes = plt.subplots(1, len(exps), figsize=(3.2 * len(exps), 2.75), squeeze=False)
        for k, (ax, e) in enumerate(zip(axes[0], exps)):
            fig11_panel(ax, rows, e)
            ax.set_xlabel(ax.get_xlabel() + "\n(%s) RDMA %s" % ("ab"[k], e.split("_")[0]))
        h, l = axes[0][0].get_legend_handles_labels()            # one legend for both panels: a row per metric, a column per policy
        n = len(h) // len(F11_MET); order = [i * n + q for q in range(n) for i in range(len(F11_MET))]
        fig.tight_layout(pad=0.2, w_pad=0.9, rect=(0, 0, 1, 0.80))
        fig.legend([h[i] for i in order], [l[i] for i in order], ncol=n, fontsize=12, loc="upper center", bbox_to_anchor=(0.5, 1.0), frameon=True,
                   columnspacing=1.0, handlelength=2.0, handletextpad=0.4, labelspacing=0.25, borderaxespad=0.1)
        save(fig, out)

if __name__ == "__main__":
    if len(sys.argv) != 4 or sys.argv[1] not in ("fig7", "fig8", "fig9", "fig11"): sys.exit(__doc__)
    {"fig7": fig7, "fig8": fig8, "fig9": fig9, "fig11": fig11}[sys.argv[1]](sys.argv[2], sys.argv[3])
