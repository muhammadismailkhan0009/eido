#!/usr/bin/env python3
"""Compare identical timer workloads with and without explicit flow."""
import argparse
import json
import platform
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--cli", type=Path, required=True)
parser.add_argument("--repeats", type=int, default=7)
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
if args.repeats < 1:
    parser.error("repeats must be positive")
samples = {"sequential": [], "flow": []}
with tempfile.TemporaryDirectory(prefix="eido-flow-bench-") as directory:
    binary = Path(directory) / ("flow.exe" if platform.system() == "Windows" else "flow")
    subprocess.run([str(args.cli.resolve()), "build",
                    str(ROOT / "benchmarks/concurrency/flow/module.yaml"),
                    "--memory=gc", "-o", str(binary)], cwd=ROOT, check=True, timeout=180)
    for repeat in range(args.repeats + 1):
        modes = list(samples)
        if repeat % 2:
            modes.reverse()
        for mode in modes:
            start = time.perf_counter()
            run = subprocess.run([str(binary), mode], capture_output=True,
                                 text=True, check=True, timeout=30)
            elapsed = time.perf_counter() - start
            if run.stdout.strip() != "24":
                raise RuntimeError(f"{mode}: {run.stdout!r} {run.stderr!r}")
            if repeat:
                samples[mode].append(elapsed)
medians = {mode: statistics.median(times) for mode, times in samples.items()}
report = {"platform": platform.platform(), "workload": "two independent 100ms timer waits, one I/O worker, two CPU workers; identical result 24", "measurement": "wall clock including startup and shutdown, one warmup, alternating order", "samples_seconds": samples, "median_seconds": medians, "speedup": medians["sequential"] / medians["flow"]}
args.output.parent.mkdir(parents=True, exist_ok=True)
args.output.write_text(json.dumps(report, indent=2) + "\n")
print(json.dumps(report, indent=2))
