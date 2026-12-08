#!/usr/bin/env bash
# Program the TARDIS policy registers (register map v3: one 512 B page per egress) through BAR0 (sw/pci_mem).
#
#   sudo ./tardis_set.sh <BDF> [-e <egress>] <cmd> ...      egress 0 USP.RQ (default), 1 USP.CC, 2 DSP0.RQ, 3 DSP0.CC, 4 DSP1.RQ, 5 DSP1.CC
#
#   global (not per egress)
#     scheme <0|1|2|3|4> [direct]    0 RR, 1 WRR, 2 DRR, 3 A-DRR, 4 D-DRR (enable bit set); 'direct' = quanta straight from the flow registers
#     cap                            decode CAP (version, N_FLOW, N_TABLE, N_EG)
#   per egress (-e)
#     flow <k> <up|dn> <Q> [w] [g] [lat]   policy of flow k, one direction (RQ egress: up = MemWr/payload, dn = MemRd; CC egress: up = completions)
#     table <e> <ingress> <rid> <mask> <flow> | table <e> off
#                                    entry e (0..15): TLPs on <ingress> whose key (RQ: requester ID; USP.CC: completer ID; DSP.CC: requester ID)
#                                    matches <rid> on the bits NOT set in <mask> go to <flow>; lowest e wins. Ingress order: USP egresses
#                                    0 = DSP1 port, 1 = DSP0 port (E1: 2 = PIO); DSP egresses 0 = host, 1 = peer DSP
#     hdr <DW>                       HDR_DW charged per TLP (default 4 on RQ, 3 on CC egresses)
#     qscale <up> <dn>               A-DRR quanta scale per direction (defaults 2048 / 4096)
#     ce <up_DW> <dn_DW>             link capacity per epoch for D-DRR (Gen4 x8 ~ 35000, Gen3 x8 ~ 18400)
#     cemode <0|1>                   1 = D-DRR uses the measured carried DW of the last epochs as C_e (child-switch / slow-link mode)
#     omax <DW>                      fabric read window of this RQ egress (default 8192; 0x1FFFF = effectively off)
#     hol <stall_cycles>|off         head-of-line fallback of this egress (link-aggregate quanta boost; default off, threshold 250)
#     omaxk <k> <DW>                 per-flow window cap for flow k (0 = no cap)
#     dbg                            decode the egress debug block (live quanta, controller state, per-epoch counters; credit 0 = normal, 1 = low, 2 = recovery)
#     show                           page summary: EGLB words, flows 0..3 both directions, valid table entries
#   all egresses
#     showall                        'show' for all six pages
#
# Flow register: [15:0] Q_host [23:16] w [24] enable [25] lat_sens [63:32] g (DW/epoch). Writes take effect at the next epoch boundary.
set -u
BDF=${1:?usage: $0 <BDF> [-e egress] <cmd> ...}; shift
EG=0; if [ "${1:-}" = "-e" ]; then EG=${2:?egress}; shift 2; fi
RES=/sys/bus/pci/devices/$BDF/resource0
PM=${PCI_MEM:-$(dirname "$0")/pci_mem/pci_mem}
rd()  { "$PM" "$RES" "$1" d 2>/dev/null | grep -E '^0x' | tail -1; }
[ -r "$RES" ] && [ -w "$RES" ] || { echo "cannot open $RES (run with sudo)" >&2; exit 1; }
rdv() { rd "$1" | awk '{print $2}'; }
wr()  { "$PM" "$RES" "$1" d --fixed "$2" >/dev/null 2>&1; }
hx()  { printf '0x%x' "$1"; }
BASE=$(( 0x200 + EG * 0x200 ))
EGLB0=$(( BASE + 0x100 )); EGLB1=$(( BASE + 0x108 )); EGLB2=$(( BASE + 0x110 )); OMK=$(( BASE + 0x118 )); DBG=$(( BASE + 0x180 ))
EGNAME=(USP.RQ USP.CC DSP0.RQ DSP0.CC DSP1.RQ DSP1.CC)

show_page() {
  local e=$1; local b=$(( 0x200 + e * 0x200 )); local v
  printf '== egress %d (%s) page %s\n' "$e" "${EGNAME[$e]}" "$(hx $b)"
  v=$(rdv $(hx $(( b + 0x100 )))); [ -n "$v" ] && printf '  EGLB0 HDR %d  QS_up %d  QS_dn %d  c_e_mode %d\n' $(( v & 0xFF )) $(( (v>>8)&0xFFFF )) $(( (v>>24)&0xFFFF )) $(( (v>>40)&1 ))
  v=$(rdv $(hx $(( b + 0x108 )))); [ -n "$v" ] && printf '  EGLB1 C_e_up %d  C_e_dn %d\n' $(( v & 0xFFFFFFFF )) $(( (v>>32)&0xFFFFFFFF ))
  v=$(rdv $(hx $(( b + 0x110 )))); [ -n "$v" ] && printf '  EGLB2 O_MAX %d\n' $(( v & 0x1FFFF ))
  for m in 0 1 2 3; do v=$(rdv $(hx $(( b + 0x118 + 8*m )))); [ -n "$v" ] && printf '  OMAXK flow%d %d  flow%d %d\n' $((2*m)) $(( v & 0x1FFFF )) $((2*m+1)) $(( (v>>32)&0x1FFFF )); done
  for k in 0 1 2 3; do for d in 0 1; do v=$(rdv $(hx $(( b + 16*k + 8*d )))); [ -n "$v" ] && printf '  flow%d %s Q %5d w %3d en %d lat %d g %d\n' $k $([ $d = 0 ] && echo up || echo dn) $(( v & 0xFFFF )) $(( (v>>16)&0xFF )) $(( (v>>24)&1 )) $(( (v>>25)&1 )) $(( (v>>32)&0xFFFFFFFF )); done; done
  for t in $(seq 0 15); do v=$(rdv $(hx $(( b + 0x80 + 8*t )))); [ -n "$v" ] && [ $(( v >> 63 )) -eq 1 ] && printf '  table[%2d] key %04x mask %04x ingress-mask %d flow %d\n' $t $(( v & 65535 )) $(( (v>>16) & 65535 )) $(( (v>>32)&0xFF )) $(( (v>>40)&15 )); done
}

case "${1:-show}" in
  scheme) s=${2:?}; d=0; [ "${3:-}" = direct ] && d=1; wr 0x008 $(hx $(( (d<<9) | (1<<8) | (s & 7) ))); rd 0x008 ;;
  cap)    v=$(rdv 0x000); printf 'version %d N_FLOW %d N_TABLE %d FIFO_K %d N_EG %d\n' $(( v & 0xFF )) $(( (v>>8)&0xFF )) $(( (v>>16)&0xFF )) $(( (v>>24)&0xFF )) $(( (v>>56)&0xFF )) ;;
  flow)   k=${2:?flow}; d=${3:?up|dn}; q=${4:?Q}; w=${5:-1}; g=${6:-0}; lat=${7:-0}
          if [ "$d" = dn ]; then off=$(( BASE + 16*k + 8 )); else off=$(( BASE + 16*k )); fi
          val=$(( (g<<32) | (lat<<25) | (1<<24) | ((w&255)<<16) | (q&65535) ))
          wr $(hx $off) $(hx $val); rd $(hx $off) ;;
  table)  e=${2:?entry}; off=$(hx $(( BASE + 0x80 + 8*e )))
          if [ "${3:-}" = off ]; then wr $off 0x0; else
            ing=${3:?ingress}; rid=${4:?rid}; mask=${5:?mask}; fl=${6:?flow}
            val=$(( (1<<63) | ((fl&15)<<40) | ((1<<ing)<<32) | ((mask&65535)<<16) | (rid&65535) ))
            wr $off $(hx $val); fi; rd $off ;;
  hdr)    cur=$(rdv $(hx $EGLB0)); val=$(( (cur & ~0xFF) | (${2:?DW} & 0xFF) )); wr $(hx $EGLB0) $(hx $val); rd $(hx $EGLB0) ;;
  qscale) up=${2:?up}; dn=${3:?dn}; cur=$(rdv $(hx $EGLB0))
          val=$(( (cur & ~(0xFFFFFFFF<<8)) | ((up&0xFFFF)<<8) | ((dn&0xFFFF)<<24) )); wr $(hx $EGLB0) $(hx $val); rd $(hx $EGLB0) ;;
  cemode) cur=$(rdv $(hx $EGLB0)); val=$(( (cur & ~(1<<40)) | ((${2:?0|1} & 1)<<40) )); wr $(hx $EGLB0) $(hx $val); rd $(hx $EGLB0) ;;
  ce)     up=${2:?up}; dn=${3:?dn}; wr $(hx $EGLB1) $(hx $(( (dn<<32) | up ))); rd $(hx $EGLB1) ;;
  omax)   cur=$(rdv $(hx $EGLB2)); wr $(hx $EGLB2) $(hx $(( (cur & ~0x1FFFF) | (${2:?DW} & 0x1FFFF) ))); rd $(hx $EGLB2) ;;
  hol)    cur=$(rdv $(hx $EGLB2)); if [ "${2:-}" = off ]; then val=$(( cur & ~(1<<40) )); else val=$(( (cur & ~(0xFFFF<<17)) | ((${2:?stall_cycles} & 0xFFFF)<<17) | (1<<40) )); fi; wr $(hx $EGLB2) $(hx $val); rd $(hx $EGLB2) ;;
  omaxk)  k=${2:?flow}; dw=${3:?DW}; off=$(( OMK + 8*(k/2) )); cur=$(rdv $(hx $off))
          if [ $(( k % 2 )) -eq 0 ]; then val=$(( (cur & ~0x1FFFF) | (dw & 0x1FFFF) )); else val=$(( (cur & ~(0x1FFFF<<32)) | ((dw & 0x1FFFF)<<32) )); fi
          wr $(hx $off) $(hx $val); rd $(hx $off) ;;
  dbg)    printf '== egress %d (%s)\n' "$EG" "${EGNAME[$EG]}"
          v=$(rdv $(hx $(( DBG + 0x00 )))); printf 'live Q_up  : flow0 %d flow1 %d flow2 %d flow3 %d\n' $(( v & 0xFFFF )) $(( (v>>16)&0xFFFF )) $(( (v>>32)&0xFFFF )) $(( (v>>48)&0xFFFF ))
          v=$(rdv $(hx $(( DBG + 0x10 )))); printf 'live Q_dn  : flow0 %d flow1 %d flow2 %d flow3 %d\n' $(( v & 0xFFFF )) $(( (v>>16)&0xFFFF )) $(( (v>>32)&0xFFFF )) $(( (v>>48)&0xFFFF ))
          v=$(rdv $(hx $(( DBG + 0x20 )))); printf 'controller : q_from_ctrl %d pol_send %d pol_rcv %d locked %d host_direct %d cclk_reset_released %d cclk_alive_bit %d credit %d | results %d policy_xfers %d epochs %d\n' \
            $(( v & 1 )) $(( (v>>1)&1 )) $(( (v>>2)&1 )) $(( (v>>3)&1 )) $(( (v>>4)&1 )) $(( (v>>5)&1 )) $(( (v>>6)&1 )) $(( (v>>7)&3 )) $(( (v>>16)&0xFFFF )) $(( (v>>32)&0xFFFF )) $(( (v>>48)&0xFFFF ))
          v=$(rdv $(hx $(( DBG + 0x28 )))); printf 'TLPs/epoch (MemWr or Cpl): flow0 %d flow1 %d flow2 %d flow3 %d\n' $(( v & 0xFFFF )) $(( (v>>16)&0xFFFF )) $(( (v>>32)&0xFFFF )) $(( (v>>48)&0xFFFF ))
          v=$(rdv $(hx $(( DBG + 0x38 )))); printf 'payload DW/epoch: flow0 %d flow1 %d\n' $(( v & 0x1FFFF )) $(( (v>>32)&0x1FFFF ))
          v=$(rdv $(hx $(( DBG + 0x40 )))); printf 'FIFO occupancy (beats): flow0 %d flow1 %d flow2 %d flow3 %d\n' $(( v & 0xFF )) $(( (v>>8)&0xFF )) $(( (v>>16)&0xFF )) $(( (v>>24)&0xFF ))
          v=$(rdv $(hx $(( DBG + 0x48 )))); printf 'SOP stall cycles/epoch: flow0 %d flow1 %d flow2 %d flow3 %d\n' $(( v & 0xFFFF )) $(( (v>>16)&0xFFFF )) $(( (v>>32)&0xFFFF )) $(( (v>>48)&0xFFFF )) ;;
  show)   for o in 0x000 0x008 0x010 0x028; do printf '%-6s ' $o; rd $o; done
          c=$(rdv 0x028); [ -n "$c" ] && printf 'COMMIT: pending %d auto_apply %d shadow_gen %d applied_gen %d epochs %d\n' $(( c & 1 )) $(( (c>>1) & 1 )) $(( (c>>8)&255 )) $(( (c>>16)&255 )) $(( c>>32 ))
          show_page $EG ;;
  showall) for e in 0 1 2 3 4 5; do show_page $e; done ;;
  *) echo "unknown command $1"; exit 1 ;;
esac
