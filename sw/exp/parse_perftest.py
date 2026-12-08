#!/usr/bin/env python3
"""Summarise a run_pair.sh result directory: per-second throughput of NIC A and NIC B and their shares.

perftest with --run_infinitely --report_gbits prints one row per second:
    #bytes  #iterations  BW peak[Gb/sec]  BW average[Gb/sec]  MsgRate[Mpps]
The steady-state window drops the first and last 2 s. Writes <dir>/series.csv and prints a summary line.
"""
import re, sys, os, statistics

def series(path):
    """(bytes, BW average) per printed row; the column is taken from the header line (perftest versions differ)."""
    rows, col = [], None
    if not os.path.exists(path):
        return rows
    for line in open(path, errors="replace"):
        if "#bytes" in line and "t_avg" in line:
            return []                                   # a latency log: handled by latency(), never as bandwidth
        if "#bytes" in line and "BW" in line:
            cols = re.split(r"\s{2,}", line.strip())
            for i, c in enumerate(cols):
                if "BW average" in c or ("BW" in c and col is None):
                    col = i
            continue
        f = line.split()
        if len(f) >= 3 and re.fullmatch(r"\d+", f[0]) and re.fullmatch(r"\d+", f[1]):
            c = col if col is not None and col < len(f) else (3 if len(f) >= 5 else 2)
            try:
                rows.append((int(f[0]), float(f[c])))
            except ValueError:
                pass
    return rows

def instances(d):
    try:
        for line in open(os.path.join(d, "meta.txt")):
            m = re.search(r"instances=(\d+)", line)
            if m:
                return int(m.group(1))
    except OSError:
        pass
    return 1

def aggregate(rows, n):
    """n perftest processes write interleaved one-row-per-second lines: sum consecutive groups of n rows."""
    if n <= 1:
        return rows
    out = []
    for i in range(0, len(rows) - n + 1, n):
        grp = rows[i:i + n]
        out.append((grp[0][0], sum(g for _, g in grp)))
    return out

def latency(path):
    """perftest *_lat row: #bytes #iterations t_min t_max t_typical t_avg t_stdev 99% 99.9% -> dict (usec)."""
    cols = None
    try:
        for line in open(path, errors="replace"):
            if "#bytes" in line and "t_avg" in line:
                cols = re.split(r"\s{2,}|\s+(?=\d)", line.strip()); continue
            f = line.split()
            if cols and len(f) >= 7 and re.fullmatch(r"\d+", f[0]) and re.fullmatch(r"\d+", f[1]):
                try:
                    return {"bytes": int(f[0]), "typical": float(f[4]), "avg": float(f[5]), "p99": float(f[7]) if len(f) > 7 else float("nan")}
                except ValueError:
                    pass
    except OSError:
        pass
    return None

def main(d):
    n_inst = instances(d)
    for x in ("A", "B"):
        for f in (f"{x}.log", f"{x}.client.log"):
            lat = latency(os.path.join(d, f))
            if lat:
                print(f"latency {x} ({f}): {lat['bytes']} B  typical {lat['typical']:.2f} us  avg {lat['avg']:.2f} us  99% {lat['p99']:.2f} us")
                break
    # the side that posts the work prints the periodic rows (the client in *_bw); take the log with more rows
    def pick(x):
        srv, cli = series(os.path.join(d, f"{x}.log")), series(os.path.join(d, f"{x}.client.log"))
        import glob
        for g in sorted(glob.glob(os.path.join(d, f"{x}.g*.log"))):      # mixed-size groups: one server log per group
            srv += series(g)
        return cli if len(cli) >= len(srv) else srv
    ra, rb = pick("A"), pick("B")                                 # raw per-process rows
    a, b = aggregate(ra, n_inst), aggregate(rb, n_inst)           # approximate time series (processes report on their own 5 s clocks)
    n = min(len(a), len(b)) if a and b else max(len(a), len(b))   # solo runs: one side empty
    with open(os.path.join(d, "series.csv"), "w") as fh:
        fh.write("second,bytesA,gbpsA,bytesB,gbpsB,shareA\n")
        for i in range(n):
            ba, ga = a[i] if i < len(a) else (0, 0.0)
            bb, gb = b[i] if i < len(b) else (0, 0.0)
            tot = ga + gb
            fh.write(f"{i},{ba},{ga:.3f},{bb},{gb:.3f},{(ga / tot if tot else 0):.4f}\n")
    # perftest prints one row per report period (5 s in --run_infinitely mode unless -D is given; one row in -D mode).
    # Drop the first row as warm-up when there are more than two rows.
    lo = 1 if n > 2 else 0
    hi = n
    def avg(s):
        v = [g for _, g in s[lo:hi]]
        return statistics.mean(v) if v else 0.0
    # steady state: mean of all per-process rows after the first report period, times the process count
    # (robust to the unaligned report periods that make the grouped series noisy)
    def avg_raw(rows):
        v = [g for _, g in rows[(n_inst if len(rows) > 2 * n_inst else 0):]]
        return statistics.mean(v) * n_inst if v else 0.0
    ga, gb = avg_raw(ra), avg_raw(rb)
    tot = ga + gb
    for i in range(n):
        xa = a[i][1] if i < len(a) else 0.0
        xb = b[i][1] if i < len(b) else 0.0
        print(f"  row {i}: A {xa:7.2f} Gb/s  B {xb:7.2f} Gb/s")
    print(f"steady state (per-process mean x {n_inst}, {len(ra)}/{len(rb)} rows): A {ga:6.2f} Gb/s  B {gb:6.2f} Gb/s  total {tot:6.2f}  share A {ga / tot if tot else 0:.3f} : B {gb / tot if tot else 0:.3f}")
    if a and b and n:
        print(f"  message size: A {a[0][0]} B, B {b[0][0]} B;  {n_inst} processes per NIC summed;  seconds A {len(a)} B {len(b)}")
    # switch-side measurement from the --dbg-at snapshot in meta.txt: payload DW per 10 us epoch -> Gb/s
    try:
        meta = open(os.path.join(d, "meta.txt")).read()
        m = re.search(r"payload DW/epoch: flow0 (\d+) flow1 (\d+)", meta)
        e = re.search(r"epoch_len=(\d+)", meta)
        if m:
            epoch_us = (int(e.group(1)) / 250.0) if e else 10.0
            p0, p1 = int(m.group(1)) * 32 / (epoch_us * 1000.0), int(m.group(2)) * 32 / (epoch_us * 1000.0)   # Gb/s
            t = p0 + p1
            print(f"switch counters (snapshot): flow0 {p0:6.2f} Gb/s  flow1 {p1:6.2f} Gb/s  total {t:6.2f}  share flow0 {p0 / t if t else 0:.3f} : flow1 {p1 / t if t else 0:.3f}")
    except OSError:
        pass

if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else ".")
