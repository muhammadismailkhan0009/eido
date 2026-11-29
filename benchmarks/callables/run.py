#!/usr/bin/env python3
"""Paired closed-world dispatch benchmark; validate checksums before timing."""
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

def invoke(args):
    return subprocess.run(list(map(str, args)), cwd=ROOT, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          check=True, timeout=180).stdout.strip()

def timed(args):
    start = time.perf_counter_ns()
    output = invoke(args)
    return output, (time.perf_counter_ns() - start) / 1e6

def fixture(directory, count):
    directory.mkdir()
    (directory / "module.yaml").write_text("module: dispatch_bench\nsources: [.]\n")
    operations = [
        f"function target{i}(Int x) returns Int {{ return x + {i}; }}"
        for i in range(count)
    ]
    lines = ["function select(Int index) returns function(Int) returns Int {"]
    for i in range(count - 1):
        lines.append(f"    if (index == {i}) {{ return target{i}; }}")
    lines.extend([f"    return target{count-1};", "}"])
    operations.extend(lines)
    (directory / "operations.eido").write_text("\n".join(operations))
    # Choose the last target (worst-case original linear chain) outside the
    # hot loop; retain all candidates in the reachable select function.
    (directory / "Main.eido").write_text(f"""
function main() returns Int {{
    var operation = select({count-1});
    var total = 0;
    for (var i = 0; i < 5000000; set i = i + 1) {{
        set total = total + operation(i);
    }}
    return total;
}}
""")
    return 5000000 * 4999999 // 2 + (count - 1) * 5000000

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before", type=Path, required=True)
    parser.add_argument("--after", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--repeats", type=int, default=7)
    args = parser.parse_args()
    if args.repeats < 1:
        parser.error("positive repetitions required")
    clis = {"before": args.before.resolve(), "after": args.after.resolve()}
    report = {"platform": platform.platform(), "repeats": args.repeats,
              "method": "paired serial randomized runs, worst-case last selector, wall clock including startup; ambient system load not controlled",
              "compiler_sha256": {k: hashlib.sha256(v.read_bytes()).hexdigest() for k, v in clis.items()},
              "cases": {}}
    with tempfile.TemporaryDirectory(prefix="eido-callables-") as tmp:
        root = Path(tmp)
        for count in (1, 8, 32, 64):
            project = root / f"targets_{count}"
            expected = str(fixture(project, count))
            binaries, samples, builds = {}, {}, {}
            for label, cli in clis.items():
                output = root / f"{label}_{count}"
                _, builds[label] = timed([cli, "build", project / "module.yaml", "--memory=none", "-o", output])
                binaries[label] = output
                samples[label] = []
                assert invoke([output]) == expected
            rng = random.Random(count)
            for _ in range(args.repeats):
                order = list(binaries)
                rng.shuffle(order)
                for label in order:
                    output, duration = timed([binaries[label]])
                    assert output == expected, (label, output, expected)
                    samples[label].append(duration)
            medians = {k: statistics.median(v) for k, v in samples.items()}
            report["cases"][str(count)] = {"expected": expected, "build_ms": builds,
                                            "samples_ms": samples, "median_ms": medians}
            print(count, medians, flush=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2) + "\n")

if __name__ == "__main__":
    main()
