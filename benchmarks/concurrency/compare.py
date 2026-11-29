#!/usr/bin/env python3
"""Paired same-source GC comparison. Run with no competing builds/workloads."""
import argparse
import json
import os
import platform
import random
import shutil
import statistics
import subprocess
import tempfile
import time
from pathlib import Path
from run import ROOT, WORKLOAD, TCP, EXPECTED, command, sha256, frame_sizes

def physical_cpus():
    if not hasattr(os, "sched_getaffinity"):
        return []
    available = sorted(os.sched_getaffinity(0))
    selected, seen = [], set()
    for cpu in available:
        try:
            topology = Path(f"/sys/devices/system/cpu/cpu{cpu}/topology")
            key = (topology.joinpath("physical_package_id").read_text(),
                   topology.joinpath("core_id").read_text())
        except OSError:
            key = cpu
        if key not in seen:
            selected.append(cpu)
            seen.add(key)
    return selected[:4]

def measure(args, expected, metrics):
    start = time.perf_counter_ns()
    out = command(["/usr/bin/time", "-f", "%U %S %M", "-o", metrics, *args], timeout=180)
    elapsed = (time.perf_counter_ns() - start) / 1e6
    if out != str(expected):
        raise RuntimeError(f"{args}: expected {expected}, got {out}")
    user, system, rss = metrics.read_text().split()
    return {"wall_ms": elapsed, "user_s": float(user), "system_s": float(system),
            "peak_rss_kib": int(rss)}

def summary(samples):
    return {"samples": samples, **{k: statistics.median(x[k] for x in samples)
            for k in samples[0]}}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--legacy-baseline-join", action="store_true",
                        help="Translate completion-only wait/waitFor to the old join/joinFor names in baseline fixtures")
    parser.add_argument("--repeats", type=int, default=5)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.repeats < 1:
        parser.error("positive repeat count required")
    nim = os.environ.get("NIM", "nim")
    report = {"platform": platform.platform(), "nim": command([nim, "--version"]).splitlines()[0],
              "policy": "gc", "cpu_model": next((l.split(":", 1)[1].strip()
                  for l in Path("/proc/cpuinfo").read_text().splitlines() if l.startswith("model name")), "unknown"),
              "repeats": args.repeats, "measurement": "paired shuffled serial samples, one warmup, process wall time and peak RSS",
              "legacy_baseline_join": args.legacy_baseline_join, "versions": {}}
    with tempfile.TemporaryDirectory(prefix="eido-paired-") as temp:
        root = Path(temp)
        executables = {}
        for label, cli in [("baseline", args.baseline), ("candidate", args.candidate)]:
            directory = root / label
            directory.mkdir()
            bench, tcp = directory / "bench", directory / "tcp"
            workload_manifest, tcp_manifest = WORKLOAD, TCP
            if label == "baseline" and args.legacy_baseline_join:
                manifests = []
                for name, manifest in [("workload-src", WORKLOAD), ("tcp-src", TCP)]:
                    target = directory / name
                    shutil.copytree(manifest.parent, target, ignore=shutil.ignore_patterns("build"))
                    for source in target.rglob("*.eido"):
                        source.write_text(source.read_text().replace(".task.waitFor(", ".task.joinFor(")
                                          .replace(".task.wait(", ".task.join("))
                    manifests.append(target / manifest.name)
                workload_manifest, tcp_manifest = manifests
            command([cli.resolve(), "build", workload_manifest, "--memory=gc", "-o", bench])
            command([cli.resolve(), "build", tcp_manifest, "--memory=gc", "-o", tcp])
            generated = next(directory.glob("*bench*generated.nim"))
            report["versions"][label] = {"cli_sha256": sha256(cli.resolve()),
                 "binary_sha256": sha256(bench), "tcp_sha256": sha256(tcp),
                 "frame_bytes": frame_sizes(generated, directory, nim)}
            executables[label] = {name: [tcp] if name == "mixed-tcp" else [bench, name]
                                  for name in EXPECTED}
        native = root / "native"
        command([nim, "c", "-d:release", "--threads:on", "--hints:off",
                 "-o:" + str(native), ROOT / "benchmarks/concurrency/native_cpu.nim"])
        cpus = physical_cpus()
        if cpus:
            os.sched_setaffinity(0, cpus)
        report["affinity_cpus"] = cpus
        metrics = root / "time.txt"
        samples = {label: {name: [] for name in EXPECTED} for label in executables}
        raw = {f"pure{n}": [] for n in (1, 2, 4)}
        for label, commands in executables.items():
            for name, cmd in commands.items():
                measure(cmd, EXPECTED[name], metrics)
        for n in (1, 2, 4):
            measure([native, str(n), "1000000"], EXPECTED["pure1"], metrics)
        rng = random.Random(1729)
        for repeat in range(args.repeats):
            modes = list(EXPECTED)
            rng.shuffle(modes)
            for name in modes:
                order = list(executables)
                rng.shuffle(order)
                for label in order:
                    result = measure(executables[label][name], EXPECTED[name], metrics)
                    samples[label][name].append(result)
                print(f"{repeat+1}/{args.repeats} {name}: " +
                      ", ".join(f"{label} {samples[label][name][-1]['wall_ms']:.2f}ms"
                                for label in executables), flush=True)
            for n in (1, 2, 4):
                raw[f"pure{n}"].append(measure([native, str(n), "1000000"], EXPECTED["pure1"], metrics))
        for label in samples:
            report["versions"][label]["workloads"] = {k: summary(v) for k, v in samples[label].items()}
        report["native_cpu_reference"] = {k: summary(v) for k, v in raw.items()}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2) + "\n")
    print("Saved", args.output, flush=True)

if __name__ == "__main__":
    main()
