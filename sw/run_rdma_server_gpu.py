#!/usr/bin/env python3
# run_rdma_server.py with a --gpu-id option (perftest on GPU memory, --use_cuda); needs PyTorch for the GPU check.
# The figure scripts use run_rdma_server.py.
import argparse
import shlex
import shutil
import signal
import subprocess
import sys
from typing import List
try:
    import torch          # only used by the --gpu-id check
except ImportError:
    torch = None

EXPERIMENTS = {
    "write_bw": "ib_write_bw",
    "read_bw":  "ib_read_bw",
    "send_bw":  "ib_send_bw",
    "write_lat":"ib_write_lat",
    "read_lat": "ib_read_lat",
    "send_lat": "ib_send_lat",
}

def which_or_die(cmd: str):
    path = shutil.which(cmd)
    if not path:
        print(f"ERROR: Required command not found in PATH: {cmd}", file=sys.stderr)
        sys.exit(2)
    return path

def parse_core_list(core_spec: str) -> List[int]:
    cores = []
    for part in core_spec.split(","):
        part = part.strip()
        if not part:
            continue
        if "-" in part:
            a, b = part.split("-", 1)
            a, b = int(a), int(b)
            if a > b:
                a, b = b, a
            cores.extend(range(a, b + 1))
        else:
            cores.append(int(part))
    return cores

def parse_size_with_units(val: str) -> int:
    """
    Convert sizes like '64', '4K', '1M', '2G' to bytes.
    Accepts upper/lowercase K/M/G, optionally with 'B' suffix.
    """
    s = val.strip().upper().replace("B", "")
    mult = 1
    if s.endswith("K"):
        mult = 1024
        s = s[:-1]
    elif s.endswith("M"):
        mult = 1024 ** 2
        s = s[:-1]
    elif s.endswith("G"):
        mult = 1024 ** 3
        s = s[:-1]
    try:
        n = int(s)
    except ValueError:
        raise argparse.ArgumentTypeError(f"Invalid size: {val}")
    if n <= 0:
        raise argparse.ArgumentTypeError(f"Size must be > 0: {val}")
    return n * mult

def check_gpu_id_exists_torch(gpu_id):
    if torch is not None and torch.cuda.is_available():
        num_gpus = torch.cuda.device_count()
        if 0 <= gpu_id < num_gpus:
            print(f"GPU ID {gpu_id} exists. Name: {torch.cuda.get_device_name(gpu_id)}")
            return True
        else:
            print(f"GPU ID {gpu_id} does not exist. Only {num_gpus} GPU(s) available.")
            return False
    else:
        print("CUDA is not available, no GPUs detected.")
        return False

        
def build_cmd(exp: str, port: int, core: int, args: argparse.Namespace) -> List[str]:
    base_bin = which_or_die(EXPERIMENTS[exp])

    cmd = []
    if not args.no_taskset:
        cmd += ["taskset", "-c", str(core)]

    cmd += [base_bin, "-F", "-p", str(port)]

    # Common knobs
    if args.ib_dev:
        cmd += ["--ib-dev", args.ib_dev]
    if args.gid_idx is not None:
        cmd += ["--gid-index", str(args.gid_idx)]
    if args.mtu:
        cmd += ["--mtu", str(args.mtu)]
    if args.tx_depth:
        cmd += ["--tx-depth", str(args.tx_depth)]
    if args.rx_depth:
        cmd += ["--rx-depth", str(args.rx_depth)]
    if args.qp:
        cmd += ["--num_of_qps", str(args.qp)]
    if args.tos is not None:
        cmd += ["--tos", str(args.tos)]

    # -a vs -s handling
    if args.all_sizes:
        cmd += ["-a"]
    elif args.size is not None:
        cmd += ["-s", str(args.size)]

    # Iterations / duration
    if args.n is not None:
        cmd += ["-n", str(args.n)]
    if args.duration is not None:
        cmd += ["-D", str(args.duration)]
    if args.run_infinitely:
        cmd += ["--run_infinitely"]

    # Raw extras passed verbatim
    if args.extra:
        cmd += shlex.split(args.extra)

    # GPU variant handling (if applicable)
    if args.gpu_id != -1:
        if check_gpu_id_exists_torch(args.gpu_id): 
            cmd += [f"--use_cuda={args.gpu_id}", "--use_cuda_dmabuf"]
        else:
            print(f"ERROR: Specified GPU ID {args.gpu_id} is invalid. Exiting.", file=sys.stderr)
            sys.exit(2)

    return cmd

def main():
    p = argparse.ArgumentParser(
        description="RDMA perftest server launcher (multiple instances, per-core binding)"
    )
    p.add_argument(
        "--exp",
        choices=sorted(EXPERIMENTS.keys()),
        required=True,
        help="Which perftest server to run."
    )
    p.add_argument("-i", "--instances", type=int, default=1,
                   help="Number of parallel server instances.")
    p.add_argument("--start-port", type=int, default=18525,
                   help="Starting port; each instance uses start-port + idx.")
    p.add_argument("--cores", type=str, default="0",
                   help="Core list for taskset, e.g. '0-3,8,10-12'. Cycles if fewer than instances.")
    p.add_argument("--no-taskset", action="store_true",
                   help="Do not use taskset for CPU affinity.")

    # Common perftest options
    p.add_argument("--ib-dev", type=str, help="ib device, e.g., mlx5_2")
    p.add_argument("--gid-idx", dest="gid_idx", type=int, help="GID index")
    p.add_argument("--mtu", type=int, help="MTU (e.g., 1024, 2048, 4096)")
    p.add_argument("--qp", type=int, help="Number of QPs")
    p.add_argument("--tx-depth", type=int, help="TX depth")
    p.add_argument("--rx-depth", type=int, help="RX depth")
    p.add_argument("--tos", type=int, help="IP TOS/DSCP")

    # Mutually-exclusive: -a vs -s
    mx = p.add_mutually_exclusive_group()
    mx.add_argument("-a", "--all-sizes", action="store_true",
                    help="Run with perftest '-a' (all message sizes).")
    mx.add_argument("-s", "--size", type=parse_size_with_units,
                    help="Message size (bytes). Accepts units like 64, 4K, 1M, 2G.")

    # Counts/duration
    p.add_argument("-n", type=int, help="Iterations for *lat or *bw tools")
    p.add_argument("-D", "--duration", type=int, help="Duration seconds for *bw tools")
    p.add_argument("--run-infinitely", action="store_true",
                   help="Run indefinitely (where supported)")

    # Pass-through for any additional flags
    p.add_argument("--extra", type=str, default="",
                   help="Extra args to append as a raw string")
    
    p.add_argument("--gpu-id", type=int, default="-1",
                   help="Run GPU ID perftest server variant (if applicable)")

    args = p.parse_args()

    # Validate binaries
    which_or_die("taskset") if not args.no_taskset else None
    which_or_die(EXPERIMENTS[args.exp])

    cores = parse_core_list(args.cores)
    if not cores:
        print("ERROR: --cores parsed to an empty set.", file=sys.stderr)
        sys.exit(2)

    procs: List[subprocess.Popen] = []

    def handle_sig(sig, frame):
        print("\nSignal received. Terminating all child processes...")
        for pr in procs:
            try:
                pr.terminate()
            except Exception:
                pass

    signal.signal(signal.SIGINT, handle_sig)
    signal.signal(signal.SIGTERM, handle_sig)

    try:
        for idx in range(args.instances):
            port = args.start_port + idx
            core = cores[idx % len(cores)]
            cmd = build_cmd(args.exp, port, core, args)
            print("Launching:", " ".join(shlex.quote(c) for c in cmd))
            pr = subprocess.Popen(cmd)
            procs.append(pr)

        rc = 0
        for pr in procs:
            pr.wait()
            if pr.returncode and rc == 0:
                rc = pr.returncode
        sys.exit(rc)
    finally:
        for pr in procs:
            if pr.poll() is None:
                try:
                    pr.terminate()
                except Exception:
                    pass

if __name__ == "__main__":
    main()
