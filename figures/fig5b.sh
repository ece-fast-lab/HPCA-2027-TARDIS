#!/usr/bin/env bash
# Figure 5(b): SSD and NIC throughput alone and together under TLP-wise round robin, by RDMA message size.
#   figures/fig5b.sh --recorded | --live     (--live: about 13 minutes)
# BF2 bars: the BlueField-2 with a DOCA-DMA flow in the SSD's place; see figures/fig8.sh. --live runs them when the
# BlueField-2 can be reached and skips them otherwise.
FIG=fig5b CASES=rr exec "$(dirname "$0")/fig8.sh" "$@"
