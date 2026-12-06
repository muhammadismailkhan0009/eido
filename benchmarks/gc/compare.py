"""Compare two prebuilt native executables of the trace_descriptors workload."""
import argparse
import json
from pathlib import Path
import statistics
import subprocess
import time

def run(path):
    start = time.perf_counter_ns()
    proc = subprocess.run([str(path)], capture_output=True, text=True, check=True)
    elapsed = (time.perf_counter_ns() - start) / 1e6
    if proc.stdout.strip() != "30000":
        raise RuntimeError(f"Incorrect checksum from {path}: {proc.stdout!r}")
    return elapsed

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--repeats", type=int, default=7)
    args = parser.parse_args()
    if args.repeats < 1:
        parser.error("--repeats must be positive")
    binaries = {"baseline": args.baseline.resolve(), "candidate": args.candidate.resolve()}
    for binary in binaries.values():
        run(binary)
    samples = {key: [] for key in binaries}
    for index in range(args.repeats):
        order = list(binaries)
        if index % 2:
            order.reverse()
        for key in order:
            samples[key].append(run(binaries[key]))
    print(json.dumps({key: {"samples_ms": values,
                           "median_ms": statistics.median(values)}
                      for key, values in samples.items()}, indent=2))

if __name__ == "__main__":
    main()
