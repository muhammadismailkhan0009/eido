"""Measure baseline and candidate bit primitives, verifying checksums."""
import argparse
import json
from pathlib import Path
import statistics
import subprocess

def run(binary, iterations):
    output = subprocess.check_output([str(binary.resolve()), str(iterations)], text=True)
    data = {}
    for line in output.splitlines():
        mode, action, ms, checksum = line.split()
        data[f"{mode}_{action}"] = (float(ms), checksum)
    return data

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--iterations", type=int, default=3_000_000)
    parser.add_argument("--repeats", type=int, default=7)
    parser.add_argument("--results", type=Path)
    args = parser.parse_args()
    if args.iterations < 1 or args.repeats < 1:
        parser.error("iterations and repeats must be positive")
    bins = {"baseline": args.baseline, "candidate": args.candidate}
    warm = {k: run(v, args.iterations) for k,v in bins.items()}
    checksums = {k: v[1] for k,v in warm["baseline"].items()}
    assert checksums == {k:v[1] for k,v in warm["candidate"].items()}
    results = {k: {mode: [] for mode in checksums} for k in bins}
    for i in range(args.repeats):
        order = list(bins)
        if i % 2:
            order.reverse()
        for name in order:
            sample = run(bins[name], args.iterations)
            assert checksums == {k:v[1] for k,v in sample.items()}
            for mode,(ms,_) in sample.items():
                results[name][mode].append(ms)
    data = {"iterations_per_case": args.iterations, "repeats": args.repeats,
            "checksums": checksums,
            "measurement": "native release, per-loop monotonic timer, alternating process order, one warmup, unpinned; no JVM/GC",
            "cases": {mode: {name: {"ms": results[name][mode], "median_ms":statistics.median(results[name][mode])}
                             for name in bins} for mode in checksums}}
    print(json.dumps(data,indent=2))
    if args.results:
        args.results.write_text(json.dumps(data,indent=2)+"\n")
if __name__ == "__main__":
    main()
