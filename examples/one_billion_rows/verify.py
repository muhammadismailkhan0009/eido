#!/usr/bin/env python3
"""Independent reference and reproducible process-inclusive measurements."""
import argparse
import json
import random
import subprocess
import tempfile
import time
from pathlib import Path


def tenths(value):
    sign = -1 if value.startswith("-") else 1
    whole, fractional = value.lstrip("-").split(".")
    return sign * (int(whole) * 10 + int(fractional))


def format_tenths(value):
    sign = "-" if value < 0 else ""
    return f"{sign}{abs(value) // 10}.{abs(value) % 10}"


def reference(path):
    stations = {}
    with path.open(encoding="utf-8") as source:
        for line in source:
            station, raw = line.rstrip("\n").split(";")
            value = tenths(raw)
            lo, hi, total, count = stations.get(station, (value, value, 0, 0))
            stations[station] = (min(lo, value), max(hi, value), total + value, count + 1)
    rows = []
    for name in sorted(stations):
        lo, hi, total, count = stations[name]
        mean = (2 * total + count) // (2 * count)
        rows.append(f"{name}={format_tenths(lo)}/{format_tenths(mean)}/{format_tenths(hi)}")
    return ("{" + ", ".join(rows) + "}\n").encode()


def generate(path, rows, stations, seed):
    rng = random.Random(seed)
    names = [f"Station-{i:05d}" for i in range(stations)]
    with path.open("w", encoding="utf-8", newline="\n") as out:
        for _ in range(rows):
            out.write(f"{rng.choice(names)};{format_tenths(rng.randrange(-999, 1000))}\n")


def run(binary, input_path, output_path, mode, expected_status=0, timeout=300):
    start = time.perf_counter()
    completed = subprocess.run([str(binary), mode, str(input_path), str(output_path)],
                               capture_output=True, text=True, timeout=timeout)
    elapsed = time.perf_counter() - start
    assert completed.returncode == 0, completed.stderr
    assert completed.stdout.strip() == str(expected_status), (mode, completed.stdout, completed.stderr)
    return elapsed


def verify(binary, root, name, data=None, rows=None, stations=413, existing_input=None, timeout=300):
    input_path = root / f"{name}.txt"
    if existing_input is not None:
        input_path = existing_input
    elif data is not None:
        input_path.write_bytes(data)
    else:
        generate(input_path, rows, stations, 42)
    expected = reference(input_path)
    timings = {}
    for mode in ("sequential", "parallel"):
        output = root / f"{name}.{mode}.out"
        timings[mode] = run(binary, input_path, output, mode, timeout=timeout)
        assert output.read_bytes() == expected, (name, mode, output.read_bytes()[:500], expected[:500])
    print(json.dumps({"case": name, "bytes": input_path.stat().st_size,
                      "rows": rows, "seconds": timings}), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--rows", type=int, default=100_000)
    parser.add_argument("--stations", type=int, default=413)
    parser.add_argument("--input", type=Path, help="verify an existing measurement file instead of generating rows")
    parser.add_argument("--workdir", type=Path, help="directory with space for generated data and temporary results")
    parser.add_argument("--timeout", type=float, default=300, help="per-process timeout in seconds")
    args = parser.parse_args()
    if args.rows < 0 or not 1 <= args.stations <= 10000 or args.timeout <= 0:
        parser.error("rows >= 0, 1 <= stations <= 10000, timeout > 0 required")
    binary = args.binary.resolve()
    with tempfile.TemporaryDirectory(prefix="eido-1brc-", dir=args.workdir) as directory:
        root = Path(directory)
        fixtures = {
            "empty": b"",
            "single": b"A;0.0",
            "edges": "Berlin;1.0\nAachen;-1.0\nBerlin;2.1\nZürich;-0.1\nZürich;0.0\nB;-0.2\nB;-0.1\nC;-99.9\nC;99.9\n東京;2.0\nÅ;3.1\n".encode(),
            "name_limit": (("é" * 50) + ";-99.9\n" + ("x" * 100) + ";99.9").encode(),
            "chunk_boundary": b"A;1.0\n" * 10922 + b"Different;9.9\n" + b"A;-2.0\n" * 10923,
            "partition_boundaries": b"Station;1.0\n" * 4000,
            "max_rows": (("é" * 50 + ";-99.9\n" + "x" * 100 + ";99.9\n") * 650).encode(),
            "fast_and_partial": b"A;01.0\nB;-0.0\nC;9.9\nD;99.9\n" * 5000 + b"Last;-1.2",
        }
        for name, data in fixtures.items():
            verify(binary, root, name, data=data)
        malformed = root / "malformed.txt"
        malformed.write_bytes(b"Station;123.4\n")
        for mode in ("sequential", "parallel"):
            run(binary, malformed, root / f"bad.{mode}.out", mode, -101)
        # Malformed rows are also rejected inside a fully available fast-path block.
        for index, row in enumerate((b"A;123.4\n", b";1.0\n", b"A;--1.0\n",
                                    b"A;1.00\n", b"A;1.\n", b"x" * 101 + b";1.0\n")):
            bad = root / f"malformed-fast-{index}.txt"
            bad.write_bytes(row + b"Valid;1.0\n" * 200)
            for mode in ("sequential", "parallel"):
                run(binary, bad, root / f"malformed-fast-{index}.{mode}.out", mode, -101)
        # A pre-existing destination must never be truncated.
        existing = root / "existing.out"
        existing.write_bytes(b"preserve me")
        run(binary, root / "single.txt", existing, "sequential", -22)
        assert existing.read_bytes() == b"preserve me"
        verify(binary, root, "generated" if args.input is None else "existing",
               rows=args.rows if args.input is None else None, stations=args.stations,
               existing_input=args.input.resolve() if args.input else None, timeout=args.timeout)
        print("PASS: all comparisons and rejection checks", flush=True)


if __name__ == "__main__":
    main()
