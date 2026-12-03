#!/usr/bin/env python3
"""Checksum-validated regular-file/mixed CPU-I/O characterization (no sleeps)."""
import argparse
import hashlib
import json
import platform
import random
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--cli", type=Path, required=True)
parser.add_argument("--repeats", type=int, default=5)
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
if args.repeats < 1:
    parser.error("positive repeat count required")
with tempfile.TemporaryDirectory(prefix="eido-io-bench-") as directory:
    root = Path(directory)
    executable = root / ("bench.exe" if platform.system() == "Windows" else "bench")
    subprocess.run([str(args.cli.resolve()), "build",
                    str(ROOT / "benchmarks/io/workload/module.yaml"), "-o", str(executable)],
                   check=True, timeout=240)
    first = bytes(range(256)) * 4096
    second = first[::-1]
    expected = {}
    for name, data in [("first.bin", first), ("second.bin", second)]:
        (root / name).write_bytes(data)
        expected[name] = hashlib.sha256(data).hexdigest()
    samples = {"seq": [], "flow": []}
    rng = random.Random(127)
    for rep in range(args.repeats + 1):
        order = ["seq", "flow"]
        rng.shuffle(order)
        for mode in order:
            started = time.perf_counter()
            result = subprocess.run([str(executable), mode, str(root)], capture_output=True,
                                    text=True, timeout=60, check=True)
            elapsed = time.perf_counter() - started
            assert result.stdout.strip() == str(8 * 2600180), result
            for name, digest in expected.items():
                assert hashlib.sha256((root / (name + ".out")).read_bytes()).hexdigest() == digest
            if rep:
                samples[mode].append(elapsed)
    report = {"platform": platform.platform(), "repeats": args.repeats,
              "workload": "8 pairs of 1 MiB file copies plus 503028-iteration CPU loop; 16 MiB input/output each",
              "measurement": "process-inclusive wall time, warmed filesystem cache, randomized paired order, checksum validation outside timing, no fsync",
              "seconds": samples,
              "median_seconds": {mode: statistics.median(values) for mode, values in samples.items()},
              "expected_stdout": 8 * 2600180, "sha256": expected}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))
