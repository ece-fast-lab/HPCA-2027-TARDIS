#!/usr/bin/env bash
# Read-only check of the testbed before a hardware experiment. Changes nothing; exit status 1 if a required item fails.
#   sw/preflight.sh
# Checks: register tool built, switch enumerated with the expected register map, upstream link at Gen4 x8, NIC A and the
# SSD present behind the switch with their links at the expected speed (NIC Gen4 x8, SSD Gen4 x4), perftest and fio
# installed, and the client machine reachable with perftest installed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
[ -x "$HERE/pci_mem/pci_mem" ] || make -C "$HERE/pci_mem" > /dev/null 2>&1
source "$HERE/exp/env.sh"
FAIL=0
ok()   { printf '  [ ok ] %s\n' "$1"; }
bad()  { printf '  [FAIL] %s\n' "$1"; FAIL=1; }
note() { printf '  [note] %s\n' "$1"; }
echo "TARDIS testbed preflight"
[ -x "$HERE/pci_mem/pci_mem" ] && ok "sw/pci_mem built" || bad "sw/pci_mem/pci_mem missing: run 'make -C sw/pci_mem'"
D=/sys/bus/pci/devices
if [ -e "$D/$SW_BDF/resource0" ]; then
  ok "switch upstream port $SW_BDF enumerated ($(cat $D/$SW_BDF/vendor):$(cat $D/$SW_BDF/device))"
  cap=$(sudo "$TARDIS_SET" "$SW_BDF" cap 2>/dev/null)
  case "$cap" in "version 3 "*) ok "register map: $cap";; *) bad "register map: expected version 3, got '${cap:-no answer (sudo?)}'";; esac
  sp="$(cat $D/$SW_BDF/current_link_speed 2>/dev/null), x$(cat $D/$SW_BDF/current_link_width 2>/dev/null)"
  case "$sp" in "16.0 GT/s"*", x8") ok "upstream link: $sp";; *) bad "upstream link: $sp, expected 16.0 GT/s x8 (run 'sw/link.sh 4')";; esac
else bad "switch upstream port $SW_BDF not found (board powered and bitstream loaded? then reboot or rescan the host)"; fi
# a downstream link that trained below its expected speed or width caps that device (seen: the SSD link at 2.5 GT/s, 0.9 GB/s)
dslink() { # $1 BDF  $2 expected speed  $3 expected width  $4 name
  local sp="$(cat $D/$1/current_link_speed 2>/dev/null), x$(cat $D/$1/current_link_width 2>/dev/null)"
  case "$sp" in "$2"*", x$3") ok "$4 link: $sp";; *) bad "$4 link: $sp, expected $2 x$3 (reboot the host to retrain it)";; esac
}
if dev=$(ibdev_of "$NIC_A_BDF" 2>/dev/null); then ok "NIC A $NIC_A_BDF: $dev"; dslink "$NIC_A_BDF" "16.0 GT/s" 8 "NIC A"; else bad "NIC A: no RDMA device at $NIC_A_BDF"; fi
ssd=""; for c in /sys/class/nvme/nvme*; do [ "$(basename "$(readlink -f "$c/device" 2>/dev/null)")" = "$NIC_B_BDF" ] && ssd=$(basename "$c"); done
if [ -n "$ssd" ]; then ok "SSD $NIC_B_BDF: $ssd"; dslink "$NIC_B_BDF" "16.0 GT/s" 4 "SSD"
elif dev=$(ibdev_of "$NIC_B_BDF" 2>/dev/null); then note "second downstream port $NIC_B_BDF holds a NIC ($dev), not the SSD: SSD experiments cannot run"
else bad "no SSD (or NIC) at $NIC_B_BDF"; fi
if dev=$(ibdev_of "$BF2_BDF" 2>/dev/null); then ok "BlueField-2 $BF2_BDF: $dev"; else note "no BlueField-2 at $BF2_BDF: the BlueField-2 half of Figure 7 cannot run"; fi
if m=$("$HERE/exp/bf2_dma.sh" --check 2>&1); then ok "BlueField-2 DOCA-DMA flow (BF2 bars of Figures 5(b) and 8)"; else note "${m:-BlueField-2 DOCA-DMA flow not available}: Figures 5(b) and 8 run without the BF2 bars"; fi
for t in ib_write_bw ib_read_bw ib_write_lat ib_read_lat fio taskset setpci python3; do command -v $t > /dev/null && ok "host: $t" || bad "host: $t not in PATH"; done
if [ "$PEER" = local ]; then note "PEER=local: no client machine"
elif ssh -o BatchMode=yes -o ConnectTimeout=5 "$PEER" "command -v ib_write_bw > /dev/null && test -e $PEER_LAUNCH_DIR/run_rdma_client.py && test -e /sys/class/net/$PEER_NET_A" 2>/dev/null; then
  ok "client $PEER: reachable, perftest installed, repository at $PEER_LAUNCH_DIR, netdev $PEER_NET_A present"
else bad "client $PEER: need key-based ssh, perftest, this repository at $PEER_LAUNCH_DIR and netdev $PEER_NET_A"; fi
ping -c 1 -W 1 "${PEER_IP_A}" > /dev/null 2>&1 && ok "RoCE path to the client ($PEER_IP_A)" || bad "no ping to the client's RoCE address $PEER_IP_A"
[ $FAIL -eq 0 ] && echo "preflight passed" || echo "preflight FAILED"
exit $FAIL
