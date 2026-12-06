"""Measure the contiguous-only Eido equality experiment against native equalRange."""
import argparse
import importlib.util
import json
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("native", type=Path)
    parser.add_argument("eido", type=Path)
    parser.add_argument("--rows", type=int, default=1_000_000)
    parser.add_argument("--repeats", type=int, default=7)
    parser.add_argument("--results", type=Path)
    args = parser.parse_args()
    if args.rows < 1 or args.repeats < 1:
        parser.error("rows and repeats must be positive")
    root = Path(__file__).resolve().parents[2]
    spec = importlib.util.spec_from_file_location("verify",root/"examples/one_billion_rows/verify.py")
    verify = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(verify)
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory)/"input.txt"
        output = Path(directory)/"out.txt"
        verify.generate(path,args.rows,413,42)
        expected = verify.reference(path)
        bins = {"native":args.native.resolve(),"eido":args.eido.resolve()}
        def run(binary,mode):
            output.unlink(missing_ok=True)
            start = time.perf_counter()
            result = subprocess.run([str(binary),mode,str(path),str(output)],capture_output=True,text=True,check=True)
            seconds = time.perf_counter()-start
            if result.stdout.strip() != "0" or output.read_bytes() != expected:
                raise RuntimeError(f"Incorrect result: {binary}/{mode}")
            return seconds
        cases = {}
        for mode in ("sequential","parallel"):
            samples = {k:[] for k in bins}
            for binary in bins.values(): run(binary,mode)
            for i in range(args.repeats):
                order = list(bins)
                if i%2: order.reverse()
                for name in order:
                    seconds = run(bins[name],mode)
                    samples[name].append(seconds)
                    print(mode,name,seconds,flush=True)
            cases[mode] = {k:{"seconds":v,"median_seconds":statistics.median(v)} for k,v in samples.items()}
        data = {"rows":args.rows,"stations":413,"seed":42,"bytes":path.stat().st_size,"repeats":args.repeats,
                "measurement":"process inclusive, warm cache, one warmup, alternating order, unpinned; same updated primitives; output verified",
                "cases":cases}
        print(json.dumps(data,indent=2))
        if args.results: args.results.write_text(json.dumps(data,indent=2)+"\n")
if __name__ == "__main__":
    main()
