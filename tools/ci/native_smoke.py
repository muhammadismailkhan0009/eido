#!/usr/bin/env python3
"""Build and execute Eido on the current native host; no emulation or cross-check."""
import argparse
import os
import platform
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
EXE = ".exe" if os.name == "nt" else ""
TRUST = [
    "--trust-syntax=eido.stdlib.syntax." + name
    for name in ("types", "lambda", "pipeline", "concurrency")
]
CASES = (
    ("concurrency_atomics", "0", []),
    ("concurrency_tasks", "0", []),
    ("concurrency_sync", "0", []),
    ("concurrency_tcp", "0", []),
    ("unified_io", "0", []),
    ("unified_files", "0", []),
    ("sdk_syntax", "48", TRUST),
    ("function_references", "109", []),
)


def invoke(args, timeout=300):
    result = subprocess.run(
        [str(arg) for arg in args], cwd=ROOT, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout,
    )
    if result.returncode:
        raise RuntimeError(f"{args}: exit {result.returncode}\n{result.stdout}")
    return result.stdout.strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, help="Use an existing native compiler")
    parser.add_argument("--timeout", type=int, default=300)
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error("timeout must be positive")
    nim = os.environ.get("NIM", "nim")
    print(platform.platform(), platform.machine(), flush=True)
    print(invoke([nim, "--version"], args.timeout), flush=True)
    with tempfile.TemporaryDirectory(prefix="eido-native-smoke-") as tmp:
        directory = Path(tmp)
        cli = args.cli.resolve() if args.cli else directory / ("eido" + EXE)
        if not args.cli:
            invoke([nim, "c", "-d:release", "--hints:off",
                    "--path:compiler/src", "--path:tools/cli/src",
                    "-o:" + str(cli), ROOT / "tools/cli/src/eido.nim"], args.timeout)
        for name, expected, trust in CASES:
            manifest = ROOT / "tests/integration" / name / "module.yaml"
            executable = directory / (name + EXE)
            # Omit --memory: verify the SDK's default policy, not an override.
            invoke([cli, "build", manifest, "-o", executable, *trust], args.timeout)
            fixture_args = []
            if name == "unified_files":
                fixture_args = [directory / "sequential-ü.bin", directory / "first.bin",
                                directory / "second.bin", "windows" if os.name == "nt" else "posix"]
            actual = invoke([executable, *fixture_args], args.timeout)
            if actual != expected:
                raise RuntimeError(f"{name}: expected {expected!r}, got {actual!r}")
            print(f"PASS {name}: {actual}", flush=True)
        print(f"PASS {len(CASES)}/{len(CASES)} native smoke cases", flush=True)


if __name__ == "__main__":
    main()
