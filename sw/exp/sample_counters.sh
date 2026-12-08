#!/usr/bin/env bash
# Sample the switch's per-epoch counters at a fixed interval -> CSV time series.
#   sample_counters.sh <out.csv> [interval_s=0.5] [egress=0] [duration_s=forever] [avg=1]
# avg = payload snapshots per point (env AVG or 5th arg): the payload register is read avg times back to back (one
# epoch each, a few ms apart) and dw/gbps/share are their mean, so a point is avg epochs of link time instead of one
# (a single epoch catches 10 us pauses of a flow as spikes). The other columns are one snapshot.
# Columns: t (s since start), q0,q1 (live Q_up flows 0/1), dw0,dw1 (payload DW per epoch), gbps0,gbps1, share0,
#          tlp0,tlp1 (MemWr/Cpl TLPs per epoch), occ0,occ1 (FIFO beats), stall0,stall1 (SOP stall cycles per epoch),
#          credit (controller credit_state: 0 normal 1 low 2 recovery), cbh,cbd,corebp (diagnostic fields, 0 on this
#          bitstream)
# Egress 0's debug block is at 0x040; other egresses at 0x200 + e*0x200 + 0x180.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; source "$HERE/env.sh"
OUT=${1:?out.csv}; IV=${2:-0.5}; EG=${3:-0}; DURS=${4:-0}; AVG=${5:-${AVG:-1}}
PM="$PCI_MEM"; RES=/sys/bus/pci/devices/$SW_BDF/resource0
if [ "$EG" -eq 0 ]; then B=$(( 0x040 )); else B=$(( 0x200 + EG * 0x200 + 0x180 )); fi
rd() { sudo "$PM" "$RES" "$(printf '0x%x' $1)" d 2>/dev/null | grep -E '^0x' | tail -1 | awk '{print $2}'; }
ep=$(rd 0x010); EPOCH_CYC=$(( ${ep:-2500} & 0xFFFFFFFF )); [ "$EPOCH_CYC" -eq 0 ] && EPOCH_CYC=2500
GB_PER_DW=$(python3 -c "print(32.0 / ($EPOCH_CYC / 250.0) / 1000.0)")     # Gb/s per (DW per epoch)
echo "t,q0,q1,dw0,dw1,gbps0,gbps1,share0,tlp0,tlp1,occ0,occ1,stall0,stall1,credit,cbh,cbd,corebp" > "$OUT"
t0=$(date +%s.%N); echo "$t0" > "${OUT%.csv}.t0"     # absolute time of t = 0
while :; do
  q=$(rd $(( B + 0x00 ))); tl=$(rd $(( B + 0x28 ))); pd=$(rd $(( B + 0x38 ))); oc=$(rd $(( B + 0x40 ))); st=$(rd $(( B + 0x48 ))); cs=$(rd $(( B + 0x20 )))
  [ -z "$q" ] && { echo "read failed" >&2; exit 1; }
  PDS="$pd"; for k in $(seq 2 "$AVG"); do PDS="$PDS $(rd $(( B + 0x38 )))"; done
  now=$(date +%s.%N)
  python3 - "$now" "$t0" "$q" "$tl" "$PDS" "$oc" "$st" "$GB_PER_DW" "${cs:-0}" >> "$OUT" <<'PY'
import sys
now,t0,q,tl,pds,oc,st,g,cs = sys.argv[1:]; q,tl,oc,st,cs=[int(x,16) for x in (q,tl,oc,st,cs)]; g=float(g)
pl = [int(x,16) for x in pds.split() if x]; pd = pl[0]
dw0 = sum(p & 0x1FFFF for p in pl) / len(pl); dw1 = sum((p >> 32) & 0x1FFFF for p in pl) / len(pl); tot = dw0 + dw1
print(f"{float(now)-float(t0):.2f},{q&0xFFFF},{(q>>16)&0xFFFF},{dw0:.0f},{dw1:.0f},{dw0*g:.2f},{dw1*g:.2f},{(dw0/tot if tot else 0):.3f},"
      f"{tl&0xFFFF},{(tl>>16)&0xFFFF},{oc&0xFF},{(oc>>8)&0xFF},{st&0xFFFF},{(st>>16)&0xFFFF},"
      f"{(cs>>7)&3},{(pd>>49)&0x7FFF},{(pd>>17)&0x7FFF},{(st>>48)&0xFFFF}")
PY
  if [ "$DURS" != 0 ] && python3 -c "import sys; sys.exit(0 if $now - $t0 >= $DURS else 1)"; then break; fi
  sleep "$IV"
done
