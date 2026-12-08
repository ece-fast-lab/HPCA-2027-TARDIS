# Site configuration for the hardware experiments. Sourced by every run script; edit the values here (or override them
# in the environment), not the scripts. The defaults describe the authors' testbed (see README.md, "Testbed").
#
# The repository must be visible at the same path on the host and on the client machine (shared file system), or set
# PEER_LAUNCH_DIR to its path on the client. All paths below are derived from the location of this file.

SW_BDF=${SW_BDF:-0000:97:00.0}                      # TARDIS upstream port (BAR0 holds the policy registers)
ROOT_BDF=${ROOT_BDF:-0000:96:02.0}                  # host root port above the switch (link speed changes are made here)
# register helper (BAR0 register map v3; needs sudo). MAP_VERSION is read from the CAP register.
_d="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -r "$_d/exp/env.local.sh" ] && source "$_d/exp/env.local.sh"   # settings of this installation (not in the repository); they override the defaults here
TARDIS_SET=${TARDIS_SET:-$_d/tardis_set.sh}
PCI_MEM=${PCI_MEM:-$(dirname "$TARDIS_SET")/pci_mem/pci_mem}
MAP_VERSION=${MAP_VERSION:-}
if [ -z "$MAP_VERSION" ] && [ -e "/sys/bus/pci/devices/$SW_BDF/resource0" ]; then
  _v=$(sudo "$PCI_MEM" /sys/bus/pci/devices/$SW_BDF/resource0 0x000 d 2>/dev/null | grep -E '^0x' | tail -1 | awk '{print $2}')
  [ -n "$_v" ] && MAP_VERSION=$(( _v & 0xFF ))
fi
MAP_VERSION=${MAP_VERSION:-3}
# debug snapshots (--dbg-at): egress pages to dump
DBG_EGRESSES=${DBG_EGRESSES:-"0 1 3 5"}
LAUNCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# switch-side NICs (behind the TARDIS switch), identified by PCIe BDF; the IB device name is derived from sysfs
NIC_A_BDF=${NIC_A_BDF:-0000:99:00.0}                 # DSP1 -> ingress 0 -> flow 0 (default table)
NIC_B_BDF=${NIC_B_BDF:-0000:9a:00.0}                 # DSP0 -> ingress 1 -> flow 1
SSD_BDF=${SSD_BDF:-$NIC_B_BDF}                       # the SSD sits on DSP0 (flow 1) in the SSD + NIC experiments
BF2_BDF=${BF2_BDF:-0000:34:00.0}                     # BlueField-2 (not behind the switch): baseline of Figures 5(b) and 7
BF2_IP=${BF2_IP:-192.168.100.31}                     # RoCE address of the BlueField-2 port on the host
PEER_NET_BF2=${PEER_NET_BF2:-ens1f0np0}              # client netdev cabled to the BlueField-2
# BlueField-2 DOCA-DMA flow (bf2_dma.sh: the BlueField-2 bars of Figures 5(b) and 8)
BF2_DPU=${BF2_DPU:-ubuntu@bluefield2}                 # ssh login on the BlueField-2's Arm side (key login, or SSHPASS in the environment)
BF2_DPU_IP=${BF2_DPU_IP:-${BF2_DPU#*@}}              # address the host program connects to
BF2_DMA_PORT=${BF2_DMA_PORT:-12345}
BF2_CTL=${BF2_CTL:-}                                 # empty: bf2_ctl.sh is the forced command of this account's key on the BlueField-2; with a normal login, its path there
BF2_DMA_HOST=${BF2_DMA_HOST:-$_d/bf2_dma/host/build/doca_ssd_host}                   # host program (sw/bf2_dma, built with meson)
BF2_DMA_CORE=${BF2_DMA_CORE:-20}                     # host core of the DMA program (socket 0, where the BlueField-2 sits)
BF2_SERVER_CORES=${BF2_SERVER_CORES:-8-15}           # host cores of the perftest processes on the BlueField-2's NIC (socket 0, cores 0-39)
BF2_LAT_SERVER_CORE=${BF2_LAT_SERVER_CORE:-10}       # host core of a latency run on the BlueField-2's NIC
BF2_SSH_OPTS=${BF2_SSH_OPTS:--o StrictHostKeyChecking=accept-new}
NIC_A_FLOW=0
NIC_B_FLOW=1
NIC_A_IP=${NIC_A_IP:-192.168.10.88}                  # RoCE address of NIC A on the host; the client connects here
NIC_B_IP=${NIC_B_IP:-192.168.100.88}                 # RoCE address of NIC B on the host
GID_IDX=${GID_IDX:-3}                                # RoCEv2 GID index on the switch-side NICs

# peer side (runs run_rdma_client.py). Either a remote host reachable by ssh, or "local" to use a NIC on this host
PEER=${PEER:-client}                                 # client machine: "local" or an ssh destination (key login assumed)
PEER_LAUNCH_DIR=${PEER_LAUNCH_DIR:-$LAUNCH_DIR}      # repo is on a shared NAS: same path on the peer
PEER_NET_A=${PEER_NET_A:-ens1f1np1}                  # peer netdev cabled to NIC A (192.168.10.52); IB device resolved on the peer
PEER_NET_B=${PEER_NET_B:-ens1f0np0}                  # peer netdev cabled to NIC B (192.168.100.90)
PEER_IP_A=${PEER_IP_A:-192.168.10.52}                # used only with --role client (switch-side NICs as clients)
PEER_IP_B=${PEER_IP_B:-192.168.100.90}
PEER_GID_IDX=${PEER_GID_IDX:-3}

INSTANCES=${INSTANCES:-8}                            # perftest processes per NIC, one per core (launcher -i), ports start-port+k
QPS=${QPS:-1}                                        # QPs per process
REPORT=${REPORT:-infinite}                           # infinite: --run_infinitely per-period rows (time series); duration: client -D; iters: -n ITERS on both sides (one row)
ITERS=${ITERS:-2000000}                              # iterations per process in iters mode (2 M x 512 B x 8 processes ~ 8 GB per NIC)
PERF_EXTRA=${PERF_EXTRA:---disable_pcie_relaxed}     # extra perftest flags for every process; add "-l 16" to batch WQEs (raises small-message rate per core)
PERF_EXTRA_A=${PERF_EXTRA_A:-}                       # extra flags for NIC A's processes only (e.g. "--rate_limit=10 --rate_units=g --rate_limit_type=HW")
PERF_EXTRA_B=${PERF_EXTRA_B:-}                       # same for NIC B (endpoint-side pacing baseline)
INSTANCES_B=${INSTANCES_B:-}                         # processes for NIC B when different from INSTANCES (e.g. a 1-process latency probe on A, 8 on B)
PERIOD=${PERIOD:-}                                   # infinite mode: report every PERIOD s (adds -D PERIOD; perftest default 5). Try PERIOD=1.
SERVER_CORES_A=${SERVER_CORES_A:-60-67}              # host: socket 1 (cores 40-79) is local to the switch's root port
SERVER_CORES_B=${SERVER_CORES_B:-68-75}
CLIENT_CORES_A=${CLIENT_CORES_A:-0-7}                # client: 14 physical cores 0-13, HT siblings 14-27
CLIENT_CORES_B=${CLIENT_CORES_B:-8-13,14-15}          # 14-15 are the siblings of 0-1 (shared lightly)
PORT_A=${PORT_A:-18525}
PORT_B=${PORT_B:-18625}
OUT_ROOT=${OUT_ROOT:-$LAUNCH_DIR/../out/runs}

# NVMe block device behind a BDF, e.g. 0000:9a:00.0 -> /dev/nvme0n1
ssd_of() { local c n; for c in /sys/class/nvme/nvme*; do [ "$(basename "$(readlink -f "$c/device" 2>/dev/null)")" = "$1" ] || continue
             n=$(basename "$c"); [ -b "/dev/${n}n1" ] && { echo "/dev/${n}n1"; return; }; done; echo "ERROR: no NVMe device at $1" >&2; return 1; }
# IB device name from a BDF (sysfs), e.g. 0000:99:00.0 -> mlx5_2
ibdev_of() { for d in /sys/class/infiniband/*; do [ "$(basename "$(readlink -f "$d/device")")" = "$1" ] && basename "$d" && return; done; echo "ERROR: no IB device for $1" >&2; return 1; }
