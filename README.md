# TARDIS: Traffic-Adaptive Reconfigurable PCIe Switch for Dynamic Intra-Host Network Management

This repository contains the artifact for the HPCA 2027 paper **"TARDIS: Traffic-Adaptive Reconfigurable PCIe Switch for Dynamic Intra-Host Network Management."** It includes the prebuilt device image, the simulator, the host software, the experiment scripts with their recorded runs, and the plotting tools used in the paper. The switch RTL, RTL testbenches and Vivado project are coming soon.

TARDIS is a PCIe switch prototype on an AMD Versal VCK190: one upstream port to the host and two downstream ports, each PCIe Gen4 x8. Every egress has a per-flow scheduler that the host programs at runtime: TLP-wise round robin (RR), deficit round robin (DRR), adaptive DRR (A-DRR) and debt-based DRR with minimum guarantees (D-DRR).

## Artifact contents

| Path | Contents |
|---|---|
| `bitstream/` | Prebuilt device image for the VCK190, and `program_fpga.tcl`, which programs it over JTAG |
| `model/` | Cycle-level simulator of the arbitration and controller logic for multi-level switch trees |
| `sw/` | Host tools: `pci_mem` (BAR access), `tardis_set.sh` (policy registers), `link.sh`, `preflight.sh`, perftest launchers `run_rdma_{server,client}.py` (`*_gpu.py`: the same with a `--gpu-id` option for GPU memory, needs PyTorch; not used by the figures), experiment drivers in `exp/` |
| `figures/` | One script per reproduced figure, and the plot scripts |
| `data/` | Recorded data that Figures 13 and 14 refer to (Vivado reports, simulator output) |

Figures reproduced by the artifact:

| Figure | Content | Script | Needs |
|---|---|---|---|
| 5(b) | SSD and NIC throughput alone and together under RR, by RDMA message size, on TARDIS and on the BlueField-2 | `figures/fig5b.sh` | testbed |
| 7 | RDMA write goodput and read latency: TARDIS (RR) against the BlueField-2 embedded switch | `figures/fig7.sh` | testbed |
| 8 | As 5(b), with DRR and A-DRR on TARDIS | `figures/fig8.sh` | testbed |
| 9 | Weighted partition (A-DRR) and minimum guarantees (D-DRR) | `figures/fig9.sh` | testbed |
| 10 | NIC guarantee across a Gen4 to Gen3 retrain | `figures/fig10.sh` | testbed |
| 11 | Latency of small RDMA writes and reads on a NIC that also carries bulk RDMA writes, against co-located fio throughput, under RR, DRR and D-DRR | `figures/fig11.sh` | testbed |
| 13 | LUTs and dynamic power against flows and ports | `figures/fig13.sh` | Python (re-plot of recorded Vivado reports) |
| 14 | Shares of 24 flows across one to three switch levels | `figures/fig14.sh` | Python (simulator) |

<!-- TODO(Fig. 12): add the DPDK applications and the traces to the repository, name their directories here, and remove this line. -->
The DPDK applications and the traces of Figure 12 are included, but the figure is not run in the evaluation. Its
latencies are hardware timestamps taken by a second FPGA on the client machine, and with that FPGA installed the
testbed cannot run the RDMA experiments of the other figures.

## Requirements

### Hardware

Figures 13 and 14 need no hardware. Figures 5(b) and 7 to 11 need the testbed:

| Role | Hardware |
|---|---|
| Host | Dual-socket Intel Xeon Ice Lake server; VCK190 in a PCIe Gen4 x16 slot |
| Behind the switch | NVIDIA ConnectX-6 Dx 100 GbE NIC (downstream port 1, flow 0); Samsung PM1743 NVMe SSD (downstream port 0, flow 1) |
| Baseline | NVIDIA BlueField-2 in another slot of the host (its embedded PCIe switch is the baseline of Figures 5(b), 7 and 8) |
| Client | Second server with a ConnectX-6 Dx, one port cabled to the NIC behind the switch and one to the BlueField-2 |

All hardware figures run on the one bitstream in `bitstream/`. The arbitration scheme, weights and guarantees are
register writes, so no figure needs the FPGA to be reprogrammed.

### Host software

Without the testbed: Linux, Python 3.8 or later with `numpy` and `matplotlib`.

On the testbed, both machines have MLNX_OFED with `perftest`; the host also has `fio` and `pciutils`. The host runs
Linux 6.2 with the IOMMU off (`intel_iommu=off`). The scripts use `sudo`
for the register tool (`sw/tardis_set.sh`, `sw/pci_mem/pci_mem`), `setpci` and `fio` on the raw SSD (reads only, fio runs
with `--readonly`). The scripts start the RDMA clients over key-based `ssh` from the host to the client, which needs
only `sw/run_rdma_client.py`, at the repository's path or at `PEER_LAUNCH_DIR`.

The BlueField-2 bars of Figures 5(b) and 8 use the DOCA-DMA flow in `sw/bf2_dma/` (the host part builds with
`meson setup build && ninja -C build` in `sw/bf2_dma/host` and needs DOCA on the host; the DPU part is built on the
BlueField-2). The scripts start and stop the DPU part over `ssh` to the BlueField-2's Arm side (`BF2_DPU` in
`sw/exp/env.sh`), only through the control script `sw/bf2_dma/dpu/bf2_ctl.sh`; the key can be restricted to that script.

### Recorded data

Figure 13 is plotted from the recorded post-synthesis utilization and power reports (Vivado 2021.2, xcvc1902,
out-of-context, 250 MHz) in `data/fig13/`. Synthesis is not re-run. `data/fig14/shares.csv` is the simulator output
that `figures/fig14.sh` compares its re-run with.

## Common setup

Steps 2 to 4 are needed for live runs on the testbed only.

### 1. Clone the repository

```bash
git clone https://github.com/ece-fast-lab/HPCA-2027-TARDIS.git
cd HPCA-2027-TARDIS
```

### 2. Build the register tool

```bash
make -C sw/pci_mem
```

### 3. Configure the installation

Addresses, device names and core lists are in `sw/exp/env.sh`; the defaults are those of our testbed. Settings of one
installation (for example the paths of root-owned copies of the register tools that `sudo` may run, `PEER`, or
`BF2_DPU`) go into `sw/exp/env.local.sh`, which `env.sh` reads first and which is not in the repository. On our
testbed the reviewer account has the working copy in `~/Tardis` on the host, with these settings in place; all
commands are run there.

### 4. Verify the testbed

```bash
sw/preflight.sh               # read-only check: register map, link speed, devices, client
sw/exp/bf2_dma.sh --check     # tells whether the BlueField-2 bars of Figures 5(b) and 8 can run
```

If the BlueField-2 check fails, or with `BF2=0`, the two figure scripts skip the BlueField-2 bars and say so.

## Experiments

Each hardware script takes `--live` (run on the testbed, results in `out/fig<N>/`) or `--recorded` (plot recorded
runs without running). The recorded runs of the hardware figures are in `data/fig<N>/` of the working copy on our
testbed and are not in the repository; without them `--recorded` plots the results of the last `--live` run. Every
figure script writes `out/fig<N>.pdf` and prints the plotted values. The run times below are those of `--live`. The
figures in the paper were measured on earlier builds of the switch, so absolute values differ by a few percent.

One experiment at a time: the switch registers, the link and the devices are shared. The scripts take a host-wide
lock (`/tmp/tardis-testbed.lock`), and a second live run started meanwhile exits with a message and changes nothing.
Each script checks the testbed first, writes its runs to `out/fig<N>/runs/`, one line per run to
`out/fig<N>/results.txt`, the plot to `out/fig<N>.pdf`, and returns the switch to its default policy when it exits.

### Figure 7: RDMA through TARDIS against the BlueField-2

```bash
figures/fig7.sh  --live       # about 8 minutes
```

### Figures 5(b) and 8: SSD and NIC throughput alone and together

```bash
figures/fig5b.sh --live       # about 13 minutes (the RR and BlueField-2 bars of fig8)
figures/fig8.sh  --live       # about 25 minutes
```

BlueField-2 bars: the storage flow is DOCA-DMA, 64 KB reads from the BlueField-2's Arm side into host memory at queue
depth 2 (64 KB as fio's block size), next to 8 processes of RDMA writes through the BlueField-2's NIC.

### Figure 9: weighted partition and minimum guarantees

```bash
figures/fig9.sh  --live       # about 8 minutes
```

### Figure 10: NIC guarantee across a link retrain

```bash
figures/fig10.sh --live       # about 5 minutes
```

`figures/fig10.sh --live` retrains the upstream link to Gen3 at 20 s of each run and returns it to Gen4 when it exits,
also after Ctrl-C or an error. `sw/link.sh` prints the link speed; `sw/link.sh 4` restores Gen4 by hand.

### Figure 11: RDMA latency against co-located fio throughput

```bash
figures/fig11.sh --live       # about 1 hour
```

### Figures 5(b) and 7 to 11 from the recorded runs (on our testbed, no experiment is run)

```bash
for f in 5b 7 8 9 10 11; do figures/fig$f.sh --recorded; done   # plot the recorded testbed runs, seconds
```

### Figure 13: LUTs and dynamic power (no hardware)

```bash
figures/fig13.sh              # seconds
```

### Figure 14: flow shares across switch levels (no hardware)

```bash
figures/fig14.sh              # 30 simulator runs in parallel, about 15 minutes on 24 cores (JOBS=<n> to change)
figures/fig14.sh --recorded   # plot the recorded runs instead, seconds
```

The simulator is deterministic. `figures/fig14.sh` compares its re-run with `data/fig14/shares.csv` and reports whether
all 30 runs are identical, then prints the per-level values quoted in the paper.


