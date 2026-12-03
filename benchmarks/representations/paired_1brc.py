#!/usr/bin/env python3
"""Compare already-built executables with identical generated 1BRC inputs."""
import argparse
import importlib.util
import json
from pathlib import Path
import statistics
import tempfile

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("verify", ROOT / "examples/one_billion_rows/verify.py")
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--rows", type=int, default=1000000)
    parser.add_argument("--repeats", type=int, default=3)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    binaries = {"before": args.before.resolve(), "after": args.after.resolve()}
    samples = {name: {mode: [] for mode in ("sequential", "parallel")} for name in binaries}
    with tempfile.TemporaryDirectory(prefix="eido-paired-1brc-") as directory:
        root = Path(directory)
        data = root/"data.txt"
        verify.generate(data,args.rows,413,42)
        expected = verify.reference(data)
        for rep in range(args.repeats):
            for name in (list(binaries) if rep%2==0 else list(reversed(binaries))):
                for mode in ("sequential","parallel"):
                    out = root/f"{rep}-{name}-{mode}.out"
                    elapsed = verify.run(binaries[name],data,out,mode)
                    assert out.read_bytes() == expected
                    samples[name][mode].append(elapsed)
        result = {"rows":args.rows,"bytes":data.stat().st_size,"repeats":args.repeats,
                  "samples":samples,
                  "median_s":{name:{mode:statistics.median(values) for mode,values in modes.items()} for name,modes in samples.items()},
                  "method":"Identical input, alternating binary order, independent output validation, process-inclusive wall time; no fixed CPU frequency/cache isolation."}
        args.output.write_text(json.dumps(result,indent=2)+"\n")
        print(json.dumps(result,indent=2),flush=True)

if __name__ == "__main__":
    main()
