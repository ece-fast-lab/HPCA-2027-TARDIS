#!/usr/bin/env bash
# Show or set the speed of the switch's upstream link (the link between the host root port and the TARDIS upstream port).
#   sw/link.sh            print the current speed and width
#   sw/link.sh 4          retrain to Gen4 (16 GT/s), the default state of the testbed
#   sw/link.sh 3          retrain to Gen3 (8 GT/s)
# Setting needs sudo (setpci on the root port: Link Control 2 target speed, then Link Control retrain).
# Exit status 1 if the link does not come up at the requested speed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SW_BDF=${SW_BDF:-0000:97:00.0}; ROOT_BDF=${ROOT_BDF:-0000:96:02.0}
sta() { local d=/sys/bus/pci/devices/$SW_BDF; echo "$(cat $d/current_link_speed 2>/dev/null), x$(cat $d/current_link_width 2>/dev/null)"; }
retrain_cmd() { echo "sudo setpci -s $ROOT_BDF CAP_EXP+0x30.w=0x000$1:0x000f; sudo setpci -s $ROOT_BDF CAP_EXP+0x10.w=0x0020:0x0020"; }
case "${1:-}" in
  "")        echo "upstream link ($SW_BDF): $(sta)";;
  --cmd)     retrain_cmd "${2:?3|4}";;                       # print the retrain command (used for mid-run retrains)
  3|4)       want=$([ "$1" = 4 ] && echo 16 || echo 8)
             bash -c "$(retrain_cmd "$1")" || exit 1
             for _ in 1 2 3 4 5 6 7 8 9 10; do sleep 0.5; case "$(sta)" in "$want"*) echo "upstream link ($SW_BDF): $(sta)"; exit 0;; esac; done
             echo "ERROR: upstream link is at $(sta), expected ${want} GT/s" >&2; exit 1;;
  *)         echo "usage: $0 [3|4]" >&2; exit 1;;
esac
