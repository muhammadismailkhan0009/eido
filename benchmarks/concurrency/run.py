#!/usr/bin/env python3
"""Release-build concurrency smoke benchmarks; verify identical work before timing."""
import argparse
import hashlib
import json
import os
import platform
import random
import re
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORKLOAD = ROOT / "benchmarks/concurrency/workload/module.yaml"
TCP = ROOT / "tests/integration/concurrency_tcp/module.yaml"
EXPECTED = {
    "direct": sum(i % 7 for i in range(200_000)),
    "spawn": 128,
    "yield": 128 * sum(i % 7 + 1 for i in range(8)),
    "sleep": 128,
    "channel": sum(range(128)),
    "cpu1": 16 * sum(i % 7 + 1 for i in range(12_500)),
    "cpu4": 16 * sum(i % 7 + 1 for i in range(12_500)),
    "contention1": 16 * 32,
    "contention4": 16 * 32,
    "mixed-tcp": 0,
    "pure-direct": 16 * sum(i % 7 + 1 for i in range(1_000_000)),
    "pure1": 16 * sum(i % 7 + 1 for i in range(1_000_000)),
    "pure2": 16 * sum(i % 7 + 1 for i in range(1_000_000)),
    "pure4": 16 * sum(i % 7 + 1 for i in range(1_000_000)),
    "alloc1": 16 * sum(range(2000)),
    "alloc2": 16 * sum(range(2000)),
    "alloc4": 16 * sum(range(2000)),
    "spawn-direct": 128,
}

def command(args, timeout=180):
    return subprocess.run(list(map(str, args)), cwd=ROOT, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          check=True, timeout=timeout).stdout.strip()

def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def frame_sizes(source, directory, nim):
    """Compile-only static sizeof probe; never time the instrumented program."""
    generated = source.read_text()
    names = ["CpsFrame", "EidoTaskRunner"] + re.findall(
        r"^type (eidoCps\w+Frame)\* = object", generated, re.M)
    probe = directory / "frame_probe.nim"
    probe.write_text(generated + "\nstatic:\n" +
                     "".join(f'  echo "FRAME {n} ", sizeof({n})\n' for n in names))
    output = command([nim, "c", "--compileOnly", "--hints:off", "--threads:on",
                      "--path:" + str(ROOT / "stdlib/native/nim"),
                      "--nimcache:" + str(directory / "probe-cache"), probe])
    sizes = {n: int(size) for n, size in re.findall(r"FRAME (\w+) (\d+)", output)}
    if len(sizes) != len(names):
        raise RuntimeError("incomplete frame sizeof probe: " + output)
    return sizes

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--repeats", type=int, default=5)
    parser.add_argument("--policy", choices=["gc"], default="gc")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--timeout", type=float, default=120,
                        help="per-workload execution timeout in seconds")
    parser.add_argument("--continue-on-error", action="store_true",
                        help="record failed workloads and continue; exit nonzero if any fail")
    args = parser.parse_args()
    if args.repeats < 1 or args.timeout <= 0:
        parser.error("repetitions and timeout must be positive")
    nim = os.environ.get("NIM", "nim")
    policies = [args.policy]
    report = {"platform": platform.platform(), "cpu_count": os.cpu_count(),
              "nim": command([nim, "--version"]).splitlines()[0],
              "cli_sha256": sha256(args.cli.resolve()),
              "measurement": "wall clock including startup/shutdown; one warmup; no affinity or external baseline",
              "policies": {}, "timeout_seconds": args.timeout, "failures": []}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    def save():
        temporary = args.output.with_suffix(args.output.suffix + ".tmp")
        temporary.write_text(json.dumps(report, indent=2) + "\n")
        temporary.replace(args.output)
    with tempfile.TemporaryDirectory(prefix="eido-concurrency-bench-") as temp:
        for policy in policies:
            directory = Path(temp) / policy
            directory.mkdir()
            option = "gc"
            bench, tcp = directory / "bench", directory / "tcp"
            command([args.cli.resolve(), "build", WORKLOAD, "--memory=" + option, "-o", bench])
            command([args.cli.resolve(), "build", TCP, "--memory=" + option, "-o", tcp])
            source = directory / "eido_concurrency_bench_generated.nim"
            if not source.exists():
                source = next(directory.glob("*bench*generated.nim"))
            results = {name: [] for name in EXPECTED}
            failed = set()
            def run(name):
                executable = tcp if name == "mixed-tcp" else bench
                params = [executable] if name == "mixed-tcp" else [executable, name]
                start = time.perf_counter_ns()
                actual = command(params, timeout=args.timeout)
                elapsed = (time.perf_counter_ns() - start) / 1e6
                if actual != str(EXPECTED[name]):
                    raise RuntimeError(f"{policy}/{name}: expected {EXPECTED[name]}, got {actual}")
                return elapsed
            def attempt(name):
                try:
                    return run(name)
                except (subprocess.TimeoutExpired, subprocess.CalledProcessError, RuntimeError) as error:
                    failed.add(name)
                    report["failures"].append({"policy": policy, "workload": name, "error": str(error)})
                    print(f"{policy}/{name}: {error}", flush=True)
                    save()
                    if not args.continue_on_error:
                        raise
                    return None
            for name in EXPECTED:
                attempt(name)
            rng = random.Random(1729)
            for _ in range(args.repeats):
                order = list(EXPECTED)
                rng.shuffle(order)
                for name in order:
                    if name in failed:
                        continue
                    sample = attempt(name)
                    if sample is not None:
                        results[name].append(sample)
            report["policies"][policy] = {
                "binary_sha256": sha256(bench), "tcp_sha256": sha256(tcp),
                "frame_bytes": frame_sizes(source, directory, nim),
                "workloads": {name: {"expected": EXPECTED[name], "samples_ms": samples,
                                     "median_ms": statistics.median(samples) if samples else None,
                                     "complete": name not in failed and len(samples) == args.repeats}
                              for name, samples in results.items()}}
            save()
            print(f"{policy}: {len(EXPECTED)-len(failed)}/{len(EXPECTED)} workloads completed", flush=True)
    save()
    print(json.dumps(report, indent=2))
    if report["failures"]:
        raise SystemExit(1)

if __name__ == "__main__":
    main()
