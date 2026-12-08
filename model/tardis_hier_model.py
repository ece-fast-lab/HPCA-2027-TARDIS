#!/usr/bin/env python3
"""
Hierarchical (multi-switch) reference model for TARDIS (cycle level). Runs the scenarios of Figure 14.

Fabric = tree: host at the root, TARDIS switches at inner nodes, endpoints at the leaves.
Every switch port has an RQ egress (requests sent onto the link) with a fabric read window, a
CC egress (completions sent onto the link), and a completion tap that releases the window of the
port a read left through. Switch-to-switch links carry backpressure (the upstream switch admits
beat by beat), so congestion at the parent propagates into the child's per-flow queues.

Flow identification at an egress is a small table: (ingress port | any, function | any) -> flow.
In the runs below a parent sees a child switch as ONE flow keyed by its ingress port; the child
divides what it gets among its leaves.
Controllers run per egress per epoch: RR / WRR / DRR / A-DRR / D-DRR (float versions of the RTL
fixed point). For D-DRR a switch needs its capacity C_e; two ways are modelled:
  "static"    link rate (what a stand-alone switch assumes)
  "measured"  last epoch's achieved egress DW (what the switch can observe by itself)

Beat level: 16 DW per cycle per link direction; link rate < 1 models a slower link.

  tardis_hier_model.py [--epochs N] [--only <text in the run name>]
With TARDIS_TENANT_CSV=<file> in the environment, each run appends its per-epoch leaf shares to <file>.
"""
from __future__ import annotations
import argparse, collections, math, os
from dataclasses import dataclass, field

BEAT = 16
HDR_RQ, HDR_CC = 4, 3
MPS_DW = 128
EPOCH = 2500
LINK_EFF = (HDR_RQ + MPS_DW) / (math.ceil((HDR_RQ + MPS_DW) / BEAT) * BEAT)   # 132/144: beats carry 16 DW, a 512 B write is 9 beats
DEBT_MAX = (1 << 17) - 1

# --------------------------------------------------------------------------- TLPs and streams
@dataclass
class TLP:
    kind: str            # 'W' write, 'R' read, 'C' completion
    req: str             # requester function
    dst: str             # destination device (completer for W/R, requester's device for C)
    size: int            # payload DW (W, C) or requested DW (R)
    src_dev: str = ""    # device that issued it (W/R) or completer device (C)
    ing: str = ""        # ingress port (used for synthetic lookups)
    t: int = 0
    ing_by: dict = field(default_factory=dict)   # switch name -> ingress port it entered on (one entry per hop)
    @property
    def beats(self) -> int:
        if self.kind == "R": return 1
        return math.ceil(((HDR_RQ if self.kind == "W" else HDR_CC) + self.size) / BEAT)

def chunks(n: int):
    while n > 0:
        c = min(MPS_DW, n); yield c; n -= c

class Stream:
    """one in-order TLP stream on a link direction; beats are pulled by the receiver"""
    def __init__(self, rate: float = 1.0):
        self.q: collections.deque[TLP] = collections.deque(); self.left = 0
        self.rate = rate; self.acc = 0.0
    def push(self, t: TLP): self.q.append(t)
    def head(self) -> TLP | None: return self.q[0] if self.q else None
    def at_sop(self) -> bool: return self.left == 0
    def can_move(self) -> bool:
        """link rate: a beat may move when the accumulator reaches 1"""
        return self.acc + self.rate >= 1.0 - 1e-9
    def take_beat(self) -> TLP | None:
        self.acc = self.acc + self.rate - 1.0 if self.acc + self.rate >= 1.0 else self.acc + self.rate
        t = self.q[0]
        if self.left == 0: self.left = t.beats
        self.left -= 1
        if self.left == 0: return self.q.popleft()
        return None
    def idle_tick(self):
        if self.acc + self.rate < 1.0: self.acc += self.rate
        self.acc = min(self.acc, 1.0)

# --------------------------------------------------------------------------- egress arbiter (per port, per type)
@dataclass
class Policy:
    q: float = 128.0     # DRR quantum (DW)
    w: float = 1.0       # weight (WRR, A-DRR, D-DRR residual)
    g: float = 0.0       # guarantee (DW per epoch, D-DRR)

class Egress:
    """per-flow DRR engine with two deficits, read window, per-epoch controller"""
    def __init__(self, name: str, table: list[tuple[str | None, str | None, str]], scheme: str,
                 fifo_beats: int, slots: int, window: int | None, hdr: int, cap_dw: float):
        self.name, self.table, self.scheme = name, table, scheme
        self.sw = name.split(".")[0]
        self.flows = []
        for _, _, f in table:
            if f not in self.flows: self.flows.append(f)
        if "other" not in self.flows: self.flows.append("other")
        self.pol = {f: Policy() for f in self.flows}
        self.fifo_cap, self.slots, self.window, self.hdr = fifo_beats, slots, window, hdr
        self.cap_dw = cap_dw                      # DW per epoch the link can carry (static C_e)
        self.c_e = cap_dw; self.c_e_mode = "static"
        self.fifo = {f: collections.deque() for f in self.flows}
        self.beats = {f: 0 for f in self.flows}; self.incomplete = {f: 0 for f in self.flows}
        self.hwm = {f: 0 for f in self.flows}
        self.Q = {f: 128.0 for f in self.flows}
        self.c_up = {f: 0.0 for f in self.flows}; self.c_dn = {f: 0.0 for f in self.flows}
        self.out_dw = {f: 0 for f in self.flows}; self.fresh = {f: True for f in self.flows}; self.ptr = 0
        self.D = {f: 0.0 for f in self.flows}
        self.S = {f: 0 for f in self.flows}; self.P = {f: 0 for f in self.flows}; self.N = {f: 0 for f in self.flows}
        self.tot = {f: 0 for f in self.flows}; self.stall = {f: 0 for f in self.flows}
        self.stall_prev = {f: 0 for f in self.flows}   # stall counter at the last epoch end
        # window fairness (A-DRR integral term): accumulated share error over the last wf_window epochs for
        # flows seen within the window; clamped to +-wf_cap share-epochs; folded into the quantum update with gain wf_ki
        self.wf_window = 0; self.wf_cap = 8.0; self.wf_ki = 0.5
        self.Ew = {f: 0.0 for f in self.flows}; self.idle_ep = {f: 10**9 for f in self.flows}
        self.hist: list[dict] = []
        self.busy = 0; self.cur: TLP | None = None
        self.max_beats = math.ceil((HDR_RQ + MPS_DW) / BEAT)

    def key(self, t: TLP) -> str:
        ti = t.ing_by.get(self.sw, t.ing)
        for ing, fn, f in self.table:
            if (ing is None or ing == ti) and (fn is None or fn == t.req): return f
        return "other"

    # ingress side
    def admit(self, t: TLP) -> bool:
        k = self.key(t)
        if len(self.fifo[k]) >= self.slots: return False
        need = 1 if t.kind == "R" else self.max_beats
        return self.beats[k] + need <= self.fifo_cap
    def start(self, t: TLP):
        k = self.key(t); self.fifo[k].append(t); self.incomplete[k] = t.beats
    def beat(self, t: TLP):
        k = self.key(t); self.beats[k] += 1; self.incomplete[k] -= 1; self.hwm[k] = max(self.hwm[k], self.beats[k])

    # scheduler
    def head(self, f: str) -> TLP | None:
        q = self.fifo[f]
        if not q or (len(q) == 1 and self.incomplete[f]): return None
        return q[0]
    def charge(self, t: TLP) -> tuple[str, float]:
        if self.scheme in ("RR", "WRR"): return ("dn" if t.kind == "R" else "up", 1.0)
        if t.kind == "R": return "dn", float(t.size)
        return "up", float(t.size + self.hdr)
    def window_ok(self, t: TLP) -> bool:
        if t.kind != "R" or self.window is None: return True
        return sum(self.out_dw.values()) + t.size <= self.window
    def eligible(self, f: str) -> bool:
        h = self.head(f)
        if h is None or not self.window_ok(h): return False
        d, ch = self.charge(h)
        return (self.c_up if d == "up" else self.c_dn)[f] + (self.Q[f] if self.fresh[f] else 0) >= ch
    def refill(self, f: str):
        self.c_up[f] = min(self.c_up[f] + self.Q[f], DEBT_MAX); self.c_dn[f] = min(self.c_dn[f] + self.Q[f], DEBT_MAX)
        self.fresh[f] = False
    def pick(self) -> str | None:
        # candidates = flows with a complete head that the read window admits (the RTL's `cand`);
        # a window-blocked head is not a candidate and earns no refill
        cand = [f for f in self.flows if self.head(f) is not None and self.window_ok(self.head(f))]
        if not cand: return None
        if len(cand) == 1: return cand[0]
        n = len(self.flows)
        for _ in range(4):
            for i in range(n):
                f = self.flows[(self.ptr + i) % n]
                if f not in cand: continue
                if self.eligible(f):
                    if self.fresh[f]: self.refill(f)
                    self.ptr = (self.flows.index(f) + 1) % n
                    return f
                if self.fresh[f]: self.refill(f)
            for f in cand: self.fresh[f] = True
        return None
    def grant(self) -> TLP | None:
        f = self.pick()
        if f is None: return None
        t = self.fifo[f].popleft(); self.beats[f] -= t.beats
        d, ch = self.charge(t)
        if d == "up": self.c_up[f] = max(0.0, self.c_up[f] - ch)
        else:
            self.c_dn[f] = max(0.0, self.c_dn[f] - ch); self.out_dw[f] += t.size
        self.S[f] += t.size + (self.hdr if t.kind != "R" else 0)
        self.P[f] += t.size; self.N[f] += 1; self.tot[f] += t.size
        self.cur = t
        return t
    def release(self, req: str, ing: str, dw: int):
        k = self.key(TLP("R", req, "", 0, ing=ing))
        self.out_dw[k] = max(0, self.out_dw[k] - dw)

    # per-epoch controller (float version of the RTL)
    def controller(self, K: float = 0.5, eps: float = 0.02, q_scale: float = 2048.0, q_min: float = 8.0):
        s = self.scheme
        q_scale = getattr(self, "q_scale", q_scale)          # per-egress override (RTL register Q_SCALE, up to 65535)
        eps = getattr(self, "eps", eps)                      # per-egress override of the A-DRR dead band
        occ = {f: self.beats[f] * BEAT for f in self.flows}
        A = [f for f in self.flows if occ[f] > 0 or self.N[f] > 0]
        if s == "RR": self.Q = {f: 1.0 for f in self.flows}
        elif s == "WRR": self.Q = {f: self.pol[f].w for f in self.flows}
        elif s == "DRR": self.Q = {f: self.pol[f].q for f in self.flows}
        elif s == "ADRR":
            # anti-windup: adapt only among *backlogged* flows (queue non-empty at the epoch end). A flow that is
            # active but not backlogged is demand-limited, i.e. satisfied; pushing the others down to raise its share
            # winds the quanta up to the floor and costs ~15 epochs of recovery when its demand returns.
            # backlogged = this flow held its ingress at least once this epoch (RTL: st_stall > 0) or has a queue now
            Bk = [f for f in A if occ[f] > 0 and (self.stall[f] > self.stall_prev[f] or occ[f] >= self.fifo_cap * BEAT // 2)]
            # window fairness: flows seen within the last wf_window epochs form the window set; each accumulates
            # (target share over the window set - served share this epoch), clamped. A bursty flow builds a positive
            # debt while idle and spends it, at a larger quantum, when it returns; its steady competitor builds the
            # matching negative one. DRR (per-round) cannot express this; it is the integral term of the loop.
            for f in self.flows: self.idle_ep[f] = 0 if (self.N[f] > 0 or occ[f] > 0) else self.idle_ep[f] + 1
            if self.wf_window > 0:
                Aw = [f for f in self.flows if self.idle_ep[f] < self.wf_window]
                sww = sum(self.pol[f].w for f in Aw); spw = sum(self.P[f] for f in Aw)
                for f in self.flows:
                    if f in Aw and sww > 0 and spw > 0:
                        self.Ew[f] = max(-self.wf_cap, min(self.wf_cap, self.Ew[f] + self.pol[f].w / sww - self.P[f] / spw))
                    elif f not in Aw: self.Ew[f] = 0.0
            if len(Bk) >= 2 and sum(self.P[f] for f in Bk) > 0:
                sw = sum(self.pol[f].w for f in Bk); sp = sum(self.P[f] for f in Bk)
                for f in Bk:
                    e = self.pol[f].w / sw - self.P[f] / sp
                    ei = self.wf_ki * self.Ew[f] if self.wf_window > 0 else 0.0
                    if abs(e) > eps or abs(ei) > eps: self.Q[f] = max(q_min, min(q_scale, self.Q[f] * (1 + K * e + ei)))
                tot = sum(self.Q[f] for f in Bk)
                for f in Bk: self.Q[f] = max(q_min, self.Q[f] * q_scale / tot)
        elif s == "DDRR":
            g = {f: self.pol[f].g for f in self.flows}
            for f in self.flows:
                self.D[f] = min(DEBT_MAX, max(0.0, self.D[f] + g[f] - self.S[f])) if f in A else 0.0
            E = max(0.0, self.c_e - sum(g[f] for f in A))
            sw = sum(self.pol[f].w for f in A) or 1.0
            B = {f: (g[f] + min(occ[f], self.D[f]) + E * self.pol[f].w / sw) if f in A else 0.0 for f in self.flows}
            tot = sum(B.values())
            for f in self.flows: self.Q[f] = max(q_min, B[f] * q_scale / tot) if tot else q_min
        self.hist.append(dict(S=dict(self.S), P=dict(self.P), N=dict(self.N), Q=dict(self.Q), D=dict(self.D),
                              stall=dict(self.stall), occ=occ, c_e=self.c_e, busy=self.busy))
        self.stall_prev = dict(self.stall)
        # measured capacity for the next epoch: what this egress actually carried (when it had a backlog)
        if self.c_e_mode == "measured":
            carried = sum(self.S.values())
            target = carried if any(occ[f] > 0 for f in self.flows) and carried > 0 else self.cap_dw
            self.c_e = 0.5 * self.c_e + 0.5 * target
        self.S = {f: 0 for f in self.flows}; self.P = {f: 0 for f in self.flows}; self.N = {f: 0 for f in self.flows}

# --------------------------------------------------------------------------- devices
class Memory:
    def __init__(self, dev: str, latency: int):
        self.dev, self.lat = dev, latency
        self.pending: collections.deque[tuple[int, TLP]] = collections.deque()
    def request(self, t: TLP, now: int):
        if t.kind == "R": self.pending.append((now + self.lat, t))
    def ready(self, now: int) -> list[TLP]:
        out = []
        while self.pending and self.pending[0][0] <= now:
            _, r = self.pending.popleft()
            for c in chunks(r.size): out.append(TLP("C", r.req, r.src_dev, c, self.dev, "", now))
        return out

@dataclass
class Src:
    func: str; dst: str; kind: str; size: int; rate: float = 0.0   # size in DW (MPS_DW = 512 B); rate 0 = saturate, else DW per cycle

class Requester:
    """functions of one device, device-internal RR among pending requests, per-function tag pool"""
    def __init__(self, dev: str, srcs: list[Src], tags: int):
        self.dev, self.srcs, self.tags = dev, srcs, tags
        self.credit = [0.0] * len(srcs); self.pending: list[TLP | None] = [None] * len(srcs)
        self.reads: dict[str, collections.deque[int]] = collections.defaultdict(collections.deque)
        self.rr = 0; self.active = [True] * len(srcs)
    def outstanding(self, func: str) -> int:
        return len(self.reads[func]) + sum(1 for j, x in enumerate(self.srcs) if x.func == func and self.pending[j] is not None and x.kind == "R")
    def step(self, now: int):
        for i, s in enumerate(self.srcs):
            if self.pending[i] is not None or not self.active[i]: continue
            if s.kind == "R" and self.outstanding(s.func) >= self.tags: continue
            self.credit[i] += s.rate if s.rate > 0 else s.size
            if self.credit[i] >= s.size:
                self.credit[i] = 0 if s.rate <= 0 else min(self.credit[i] - s.size, 4 * s.size)
                self.pending[i] = TLP(s.kind, s.func, s.dst, s.size, self.dev, "", now)
    def next(self) -> TLP | None:
        n = len(self.srcs)
        for i in range(n):
            j = (self.rr + i) % n; t = self.pending[j]
            if t is not None:
                self.pending[j] = None; self.rr = (j + 1) % n
                if t.kind == "R": self.reads[t.req].append(t.size)
                return t
        return None
    def completed(self, t: TLP):
        q = self.reads.get(t.req)
        if not q: return
        q[0] -= t.size
        if q[0] <= 0: q.popleft()

# --------------------------------------------------------------------------- fabric
class Switch:
    def __init__(self, name: str, ports: list[str]):
        self.name, self.ports = name, ports
        self.rq: dict[str, Egress] = {}; self.cc: dict[str, Egress] = {}
        self.route: dict[str, str] = {}              # device -> port
        self.rx_req: dict[str, Stream] = {}; self.rx_cpl: dict[str, Stream] = {}   # from the link partner
        self.tx_req: dict[str, Stream] = {}; self.tx_cpl: dict[str, Stream] = {}   # toward the link partner
        self.rx_rr = {p: 0 for p in ports}

class Fabric:
    def __init__(self, scheme="DRR", epoch=EPOCH, fifo_tlps=16, slots=64, window=8192, latency=300, tags=64,
                 c_e_mode="static", link_rate: dict | None = None):
        self.scheme, self.epoch, self.t, self.epochs = scheme, epoch, 0, 0
        self.fifo_beats = fifo_tlps * math.ceil((HDR_RQ + MPS_DW) / BEAT)
        self.slots, self.window, self.latency, self.tags = max(slots, tags), window, latency, tags
        self.c_e_mode = c_e_mode
        self.link_rate = link_rate or {}            # (switch, port) -> rate (default 1.0)
        self.switches: dict[str, Switch] = {}
        self.mem: dict[str, Memory] = {}; self.reqr: dict[str, Requester] = {}
        self.attach: dict[tuple[str, str], tuple[str, str] | str] = {}   # (switch, port) -> (child switch, 'USP') or device
        self.dev_link: dict[str, tuple[str, str]] = {}                    # device -> (switch, port)
        self.dev_rx: dict[str, tuple[Stream, Stream]] = {}                # device <- switch streams (req, cpl)
        self.parent_of: dict[str, tuple[str, str]] = {}                   # child switch -> (parent switch, parent port)

    # ---- topology
    def add_switch(self, name: str, n_dsp: int) -> Switch:
        sw = Switch(name, ["USP"] + [f"DSP{i}" for i in range(n_dsp)]); self.switches[name] = sw; return sw
    def rate(self, sw: str, port: str) -> float: return self.link_rate.get((sw, port), 1.0)
    def connect_device(self, sw: str, port: str, dev: str, mem: bool = True):
        self.attach[(sw, port)] = dev; self.dev_link[dev] = (sw, port)
        if mem: self.mem[dev] = Memory(dev, self.latency)
        r = self.rate(sw, port)
        s = self.switches[sw]
        s.rx_req[port] = Stream(r); s.rx_cpl[port] = Stream(r)      # device -> switch
        s.tx_req[port] = Stream(r); s.tx_cpl[port] = Stream(r)      # switch -> device
        self.dev_rx[dev] = (s.tx_req[port], s.tx_cpl[port])
    def connect_switch(self, parent: str, port: str, child: str):
        self.attach[(parent, port)] = (child, "USP"); self.parent_of[child] = (parent, port)
        r = self.rate(parent, port)
        p, c = self.switches[parent], self.switches[child]
        # one stream object per direction, shared: parent's tx == child's rx and vice versa
        p.tx_req[port] = c.rx_req["USP"] = Stream(r); p.tx_cpl[port] = c.rx_cpl["USP"] = Stream(r)
        c.tx_req["USP"] = p.rx_req[port] = Stream(r); c.tx_cpl["USP"] = p.rx_cpl[port] = Stream(r)
    def add_requester(self, dev: str, srcs: list[Src], tags: int | None = None):
        self.reqr[dev] = Requester(dev, srcs, tags or self.tags)
    def devices_below(self, sw: str, port: str) -> list[str]:
        a = self.attach.get((sw, port))
        if a is None: return []
        if isinstance(a, str): return [a]
        child = self.switches[a[0]]
        return [d for p in child.ports if p != "USP" for d in self.devices_below(child.name, p)]
    def finalize(self, tables: dict[tuple[str, str, str], list] | None = None):
        """build routes and egresses; tables: (switch, port, 'RQ'|'CC') -> [(ingress|None, func|None, flow)]"""
        tables = tables or {}
        all_devs = list(self.dev_link.keys())
        for name, sw in self.switches.items():
            for p in sw.ports:
                if p == "USP":
                    below = [d for q in sw.ports if q != "USP" for d in self.devices_below(name, q)]
                    for d in all_devs:
                        if d not in below: sw.route[d] = "USP"
                else:
                    for d in self.devices_below(name, p): sw.route[d] = p
                cap = self.epoch * BEAT * self.rate(name, p) * LINK_EFF      # charged DW/epoch for MPS-sized TLPs
                rq_tab = tables.get((name, p, "RQ"), [(None, None, "other")])
                cc_tab = tables.get((name, p, "CC"), [(None, None, "other")])
                sw.rq[p] = Egress(f"{name}.{p}.RQ", rq_tab, self.scheme, self.fifo_beats, self.slots, self.window, HDR_RQ, cap)
                sw.cc[p] = Egress(f"{name}.{p}.CC", cc_tab, self.scheme, self.fifo_beats * 4, self.slots, None, HDR_CC, cap)
                for e in (sw.rq[p], sw.cc[p]): e.c_e_mode = self.c_e_mode

    def eg(self, sw: str, port: str, kind: str = "RQ") -> Egress:
        return (self.switches[sw].rq if kind == "RQ" else self.switches[sw].cc)[port]

    # ---- one cycle
    def step(self):
        now = self.t
        # devices: generate requests, answer reads
        for dev, (sw, port) in self.dev_link.items():
            s = self.switches[sw]
            r = self.reqr.get(dev)
            if r:
                r.step(now)
                if not s.rx_req[port].q:
                    t = r.next()
                    if t: s.rx_req[port].push(t)
            m = self.mem.get(dev)
            if m:
                for c in m.ready(now): s.rx_cpl[port].push(c)
        # device-side receive: devices always accept one beat per cycle per stream direction
        for dev, (sw, port) in self.dev_link.items():
            s = self.switches[sw]
            for st in (s.tx_req[port], s.tx_cpl[port]):
                h = st.head()
                if h is None: st.idle_tick(); continue
                if not st.can_move(): st.idle_tick(); continue
                done = st.take_beat()
                if done: self.deliver_to_device(dev, done)
        # switches: RX one beat per port (RR between request and completion streams), subject to admission
        for name, s in self.switches.items():
            for p in s.ports:
                if p not in s.rx_req: continue
                streams = [s.rx_req[p], s.rx_cpl[p]] if s.rx_rr[p] == 0 else [s.rx_cpl[p], s.rx_req[p]]
                moved = False
                for st in streams:
                    h = st.head()
                    if h is None: continue
                    if not st.can_move(): continue
                    if st.at_sop():
                        h.ing_by[name] = p
                        out = s.route[h.dst]
                        eg = s.cc[out] if h.kind == "C" else s.rq[out]
                        if not eg.admit(h):
                            eg.stall[eg.key(h)] += 1
                            continue
                        eg.start(h)
                    out = s.route[h.dst]
                    eg = s.cc[out] if h.kind == "C" else s.rq[out]
                    eg.beat(h); st.take_beat()
                    s.rx_rr[p] ^= 1; moved = True
                    break
                if not moved:
                    for st in streams: st.idle_tick()
        # switches: TX grants (one TLP ahead per egress stream); the receiver pulls the beats
        for name, s in self.switches.items():
            for p in s.ports:
                for eg, st in ((s.rq[p], s.tx_req[p]), (s.cc[p], s.tx_cpl[p])):
                    if eg.cur is not None and eg.cur not in st.q:        # fully taken by the receiver
                        self.on_sent(name, p, eg.cur); eg.cur = None
                    if eg.cur is None and not st.q:
                        t = eg.grant()
                        if t is not None: st.push(t)
                    if eg.cur is not None: eg.busy += 1
        self.t += 1
        if self.t % self.epoch == 0:
            self.epochs += 1; self.epoch_end()

    def on_sent(self, sw: str, port: str, t: TLP):
        """a TLP fully left switch sw through port: completions release the window of the port they entered"""
        if t.kind == "C":
            s = self.switches[sw]
            s.rq[t.ing_by[sw]].release(t.req, port, t.size)   # the read left through the port the completion entered on

    def deliver_to_device(self, dev: str, t: TLP):
        if t.kind in ("W", "R"):
            m = self.mem.get(dev)
            if m: m.request(t, self.t)
        else:
            r = self.reqr.get(dev)
            if r: r.completed(t)

    def epoch_end(self):
        for name, s in self.switches.items():
            for p in s.ports:
                for e in (s.rq[p], s.cc[p]): e.controller()

    def run(self, cycles: int):
        for _ in range(cycles): self.step()

    # ---- reporting
    def shares(self, eg: Egress, last: int = 20) -> dict[str, float]:
        h = eg.hist[-last:]
        tot = {f: sum(e["P"][f] for e in h) for f in eg.flows}; s = sum(tot.values())
        return {f: (tot[f] / s if s else 0.0) for f in eg.flows}
    def rate_of(self, eg: Egress, f: str, last: int = 20) -> float:
        """payload DW per epoch of flow f over the last epochs"""
        h = eg.hist[-last:]
        return sum(e["P"][f] for e in h) / max(1, len(h))
    def report(self, title: str, show: list[Egress]):
        print(f"\n=== {title}   ({self.epochs} epochs, scheme {self.scheme}, C_e mode {self.c_e_mode})")
        for eg in show:
            sh = self.shares(eg)
            print(f"  {eg.name:<12} busy {eg.busy/self.t:4.0%}  C_e {eg.c_e:8.0f} DW/epoch")
            for f in eg.flows:
                if eg.tot[f] == 0 and eg.stall[f] == 0: continue
                line = (f"     {f:<6} Q={eg.Q[f]:7.1f} share {sh[f]:6.3f}  rate {self.rate_of(eg, f):7.0f} DW/ep"
                        f"  stall {eg.stall[f]/self.t:5.1%}  hwm {eg.hwm[f]:4d}")
                if eg.window is not None: line += f"  out_dw {eg.out_dw[f]:6d}"
                if eg.scheme == "DDRR": line += f"  g {eg.pol[f].g:6.0f} D {eg.D[f]:7.0f}"
                print(line)

# --------------------------------------------------------------------------- helpers
def set_policy(fb: Fabric, sw: str, port: str, kind: str, **pols):
    e = fb.eg(sw, port, kind)
    for f, (q, w, g) in pols.items():
        e.pol[f] = Policy(q, w, g); e.Q[f] = q

def dump_rows(name: str, rows: list, tg: dict):
    """append the per-epoch leaf shares of the root link (one dict per epoch) to the file named by TARDIS_TENANT_CSV"""
    if not os.environ.get("TARDIS_TENANT_CSV"): return
    with open(os.environ["TARDIS_TENANT_CSV"], "a") as fh:
        fl = list(tg)
        fh.write("name," + name.replace(",", ";") + "\n" + "target," + ",".join(f"{tg[f]:.5f}" for f in fl) + "\n")
        for i, row in enumerate(rows): fh.write(f"epoch{i}," + ",".join(f"{row[f]:.5f}" for f in fl) + "\n")

# --------------------------------------------------------------------------- the runs of Figure 14
def tree_effect(effect: str, scheme: str, levels: int, tuned: bool = False, wf: int = 0, c_e_mode: str = "static", at: int = 300):
    """One effect at a time on 1/2/3 switch levels. effect = 'sizes' (24 steady tenants, 4 TLP sizes), 'bursty' (8 bursty
       20/20 + 16 steady, 512 B) or 'guar' (6 guaranteed at 8 % + 18 best effort, 512 B; 12 more best-effort tenants join at
       epoch `at` under the deepest switch). The tenants are spread round-robin over the switches. Children are keyed as one
       port at their parent; equal weights except tuned=True (guar: 11:4 for DRR, meets 8 % at 24 tenants).
       Returns the fabric, the per-tenant target shares, each tenant's path as (switch, flow) hops from the root, the bursty
       tenants and the late tenants."""
    n = 24; arrive = 12 if effect == "guar" else 0; n_all = n + arrive
    sizes = [16, 32, 64, 128] if effect == "sizes" else [128] * 4
    rr = (lambda i: 0) if levels == 1 else (lambda i: 0 if i % 3 == 0 else (1 if levels == 2 else i % 3))
    assign = lambda i: levels - 1 if i >= n else rr(i)
    devs_at = {l: [f"T{i}" for i in range(n_all) if assign(i) == l] for l in range(levels)}
    fb = Fabric(scheme, c_e_mode=c_e_mode)
    for l in range(levels): fb.add_switch(f"S{l}", len(devs_at[l]) + (1 if l < levels - 1 else 0))
    fb.connect_device("S0", "USP", "H")
    for l in range(levels):
        for j, d in enumerate(devs_at[l]):
            fb.connect_device(f"S{l}", f"DSP{j}", d); fb.add_requester(d, [Src(d, "H", "W", sizes[int(d[1:]) % 4])])
        if l < levels - 1: fb.connect_switch(f"S{l}", f"DSP{len(devs_at[l])}", f"S{l + 1}")
    tables = {}
    for l in range(levels):
        tab = [(f"DSP{j}", None, d) for j, d in enumerate(devs_at[l])]
        if l < levels - 1: tab.append((f"DSP{len(devs_at[l])}", None, f"S{l + 1}"))
        tables[(f"S{l}", "USP", "RQ")] = tab
    fb.finalize(tables)
    C = fb.eg("S0", "USP").cap_dw; g_frac = 0.08
    def leaf_pol(d):
        i = int(d[1:]); gd = effect == "guar" and i < 6
        w = (11 if gd else 4) if (tuned and scheme in ("DRR", "ADRR")) else 1
        if scheme == "DDRR" and gd: w = 0
        return (128 * max(w, 1), w, (g_frac * C if (gd and scheme == "DDRR") else 0))
    for l in range(levels):
        pols = {d: leaf_pol(d) for d in devs_at[l]}
        if l < levels - 1:
            sub = [d for m in range(l + 1, levels) for d in devs_at[m]]
            pols[f"S{l + 1}"] = (128 * max(1, sum(leaf_pol(d)[1] for d in sub)), sum(leaf_pol(d)[1] for d in sub), sum(leaf_pol(d)[2] for d in sub))
        set_policy(fb, f"S{l}", "USP", "RQ", **pols)
        e = fb.eg(f"S{l}", "USP"); e.q_scale = 256.0 * len(pols); e.wf_window = wf; e.wf_cap = 16.0; e.wf_ki = 0.5; e.eps = 0.002
    if effect == "guar" and scheme == "DDRR": tg = {f"T{i}": (g_frac if i < 6 else (1 - 6 * g_frac) / (n_all - 6)) for i in range(n_all)}
    else: tg = {f"T{i}": 1.0 / n_all for i in range(n_all)}
    paths = {f"T{i}": [(f"S{m}", f"S{m + 1}") for m in range(assign(i))] + [(f"S{assign(i)}", f"T{i}")] for i in range(n_all)}
    bursty = [f"T{i}" for i in range(8)] if effect == "bursty" else []
    late = [f"T{i}" for i in range(n, n_all)]
    for d in late: fb.reqr[d].active[0] = False
    return fb, tg, paths, bursty, late

def main():
    ap = argparse.ArgumentParser(description="TARDIS multi-switch model: the runs of Figure 14")
    ap.add_argument("--epochs", type=int, default=80, help="epochs to simulate (10 us each)")
    ap.add_argument("--only", default="", help="run only the runs whose name contains this text")
    a = ap.parse_args()
    def run(name, *args, at=300, **kw):
        if a.only and a.only not in name: return
        fb, tg, paths, bursty, late = tree_effect(*args, at=at, **kw)
        ep = 0; on = True
        while ep < a.epochs:                                      # bursty tenants: 20 epochs on, 20 off
            for d in bursty: fb.reqr[d].active[0] = on
            if ep >= at:
                for d in late: fb.reqr[d].active[0] = True
            fb.run(20 * EPOCH); ep += 20; on = not on
        hs = {sw: fb.eg(sw, "USP").hist for sw in fb.switches}; rows = []
        for i in range(len(hs["S0"])):                            # leaf share of the root link = product along the path
            row = {}
            for leaf, path in paths.items():
                v = 1.0
                for sw, key in path:
                    h = hs[sw][i]["P"]; tot = sum(h.values()) or 1; v *= h.get(key, 0) / tot
                row[leaf] = v
            rows.append(row)
        dump_rows(name, rows, tg)
        print(f"\n--- {name}"); m = {f: sum(r[f] for r in rows[40:]) / max(1, len(rows[40:])) for f in tg}
        print("  mean leaf share / target after warm-up: " + " ".join(f"{f}:{m[f] / tg[f]:.2f}" for f in tg))
        fb.report(name, [fb.eg("S0", "USP")])
    for lv in (1, 2, 3):
        for sch in ("RR", "DRR", "ADRR"):
            run(f"HE sizes L{lv} spread {sch}", "sizes", sch, lv)
            run(f"HE bursty L{lv} spread {sch}", "bursty", sch, lv, wf=100 if sch == "ADRR" else 0)
        run(f"HE guar L{lv} spread RR", "guar", "RR", lv)
        run(f"HE guar L{lv} spread DRR", "guar", "DRR", lv)
        run(f"HE guar L{lv} spread DRRt", "guar", "DRR", lv, tuned=True)
        run(f"HE guar L{lv} spread DDRR", "guar", "DDRR", lv, c_e_mode="measured")

if __name__ == "__main__":
    main()
