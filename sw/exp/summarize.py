#!/usr/bin/env python3
"""Summarise one ssd_nic.sh run directory as a single key=value line.
   summarize.py <run_dir>
nic_gbps   throughput reported by perftest
ssd_gbps   throughput reported by fio; in a co-run, bytes read by the SSD (kernel block statistics) over the window
           that perftest measures, so both numbers cover the same interval
           (in a bf2_dma.sh run: the DOCA-DMA flow on the BlueField-2; dma_lat_us is its transfer latency)
sw_nic_gbps / sw_ssd_gbps   payload carried by the switch's upstream egress for flow 0 / flow 1 (counters.csv, same
                            window; without one, the samples minus the first and last 20 %)
lat_avg / lat_p50 / lat_p99 / lat_p999   NIC latency in microseconds, median over the repeated runs"""
import sys, os, re, glob, json, csv, statistics

def fio_gbps(d):
    try:
        j = json.load(open(os.path.join(d, "fio.json")))
        return sum(job["read"]["bw_bytes"] + job["write"]["bw_bytes"] for job in j["jobs"]) * 8 / 1e9
    except (OSError, ValueError, KeyError):
        return None

def bw_rows(path):
    """BW average [Gb/s] of every result row in a perftest *_bw log."""
    rows, col = [], None
    try:
        for line in open(path, errors="replace"):
            if "#bytes" in line and "t_avg" in line: return []
            if "#bytes" in line and "BW" in line:
                cols = re.split(r"\s{2,}", line.strip())
                col = next((i for i, c in enumerate(cols) if "BW average" in c), None); continue
            f = line.split()
            if col is not None and len(f) > col and re.fullmatch(r"\d+", f[0]) and re.fullmatch(r"\d+", f[1]):
                try: rows.append(float(f[col]))
                except ValueError: pass
    except OSError:
        pass
    return rows

def lat_rows(path):
    """(size, typical, avg, p99, p99.9) of every result row in a perftest *_lat log (columns: #bytes #iterations
    t_min t_max t_typical t_avg t_stdev 99% 99.9%)."""
    rows, on = [], False
    try:
        for line in open(path, errors="replace"):
            if "#bytes" in line and "t_avg" in line: on = True; continue
            f = line.split()
            if on and len(f) >= 9 and re.fullmatch(r"\d+", f[0]) and re.fullmatch(r"\d+", f[1]):
                try: rows.append((int(f[0]), float(f[4]), float(f[5]), float(f[7]), float(f[8])))
                except ValueError: pass
    except OSError:
        pass
    return rows

def best(d, fn):
    """Rows from the log of the side that reports (client or server): the one with more rows."""
    a, b = fn(os.path.join(d, "A.client.log")), fn(os.path.join(d, "A.log"))
    return a if len(a) >= len(b) else b

def window(d):
    """Common measurement window (absolute seconds) of a co-run, written by ssd_nic.sh."""
    try:
        t0, t1 = map(float, open(os.path.join(d, "window.txt")).read().split()); return t0, t1
    except (OSError, ValueError):
        return None

def disk_gbps(d, w):
    """SSD read throughput over the window from the kernel's sectors-read counter (disk.csv)."""
    try:
        rows = [(float(r["t"]), int(r["sectors"])) for r in csv.DictReader(open(os.path.join(d, "disk.csv")))]
    except (OSError, ValueError, KeyError):
        return None
    rows = [r for r in rows if w[0] <= r[0] <= w[1]]
    if len(rows) < 2 or rows[-1][0] - rows[0][0] < 0.5 * (w[1] - w[0]): return None
    return (rows[-1][1] - rows[0][1]) * 512 * 8 / (rows[-1][0] - rows[0][0]) / 1e9

def counters(d, w):
    try:
        rows = list(csv.DictReader(open(os.path.join(d, "counters.csv"))))
    except OSError:
        return None, None
    try: t0 = float(open(os.path.join(d, "counters.t0")).read())
    except (OSError, ValueError): t0 = None
    if w and t0 is not None: rows = [r for r in rows if w[0] <= t0 + float(r["t"]) <= w[1]]
    else: n = len(rows); rows = rows[n // 5: n - n // 5] if n >= 5 else rows
    if not rows: return None, None
    return (statistics.mean(float(r["gbps0"]) for r in rows), statistics.mean(float(r["gbps1"]) for r in rows))

def dma(d, w):
    """DOCA-DMA flow of a bf2_dma.sh run: (Gb/s, latency in us) from the host program's time-stamped 2 s reports
    (MiB/s) that lie inside the window; without a window, all reports but the first two."""
    rows = []
    try:
        for line in open(os.path.join(d, "dma_host.log"), errors="replace"):
            if "Test ended" in line: break
            m = re.match(r"([\d.]+) \[STATS\] IOPS: \d+, BW: ([\d.]+) MB/s, Lat: ([\d.]+) us", line)
            if m: rows.append(tuple(float(x) for x in m.groups()))
    except OSError:
        return None
    rows = [r for r in rows if w[0] + 2 <= r[0] <= w[1]] if w else rows[2:]
    if not rows: return None
    return statistics.mean(r[1] for r in rows) * 1048576 * 8 / 1e9, statistics.mean(r[2] for r in rows)

def main(d):
    out = {}
    w = window(d)
    g = disk_gbps(d, w) if w else None
    if g is None: g = fio_gbps(d)
    if g is not None: out["ssd_gbps"] = g
    m = dma(d, w)
    if m: out["ssd_gbps"], out["dma_lat_us"] = m                      # BlueField-2: the DOCA-DMA flow takes the SSD's place
    bw = [r for run in sorted(glob.glob(os.path.join(d, "nic", "*_bw"))) for r in best(run, bw_rows)]
    if bw: out["nic_gbps"] = sum(bw)                                   # one row per process in duration mode
    lat = [best(run, lat_rows) for run in sorted(glob.glob(os.path.join(d, "nic", "*_lat*")))]
    lat = [r[0] for r in lat if r]
    if lat:
        for k, i in (("lat_p50", 1), ("lat_avg", 2), ("lat_p99", 3), ("lat_p999", 4)):
            out[k] = statistics.median(r[i] for r in lat)
        out["lat_reps"] = len(lat)
    s0, s1 = counters(d, w)
    if s0 is not None: out["sw_nic_gbps"], out["sw_ssd_gbps"] = s0, s1
    print(" ".join(f"{k}={v:.3f}" if isinstance(v, float) else f"{k}={v}" for k, v in out.items()) or "no results")

if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else ".")
