#!/usr/bin/env python3
"""Compare verified Eido and Java process-inclusive 1BRC runs on identical input."""
import argparse
import importlib.util
import json
from pathlib import Path
import platform
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("reference_1brc", ROOT / "examples/one_billion_rows/verify.py")
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--rows", type=int, default=1_000_000)
    parser.add_argument("--stations", type=int, default=413)
    parser.add_argument("--repeats", type=int, default=3)
    parser.add_argument("--input", type=Path)
    parser.add_argument("--workdir", type=Path)
    parser.add_argument("--results", type=Path)
    parser.add_argument("--timeout", type=float, default=7200)
    args = parser.parse_args()
    if args.repeats < 1 or args.rows < 0 or not 1 <= args.stations <= 10000:
        parser.error("invalid workload size or repeat count")
    with tempfile.TemporaryDirectory(prefix="eido-java-1brc-", dir=args.workdir) as temporary:
        root = Path(temporary)
        path = args.input.resolve() if args.input else root / "input.txt"
        if not args.input:
            verify.generate(path,args.rows,args.stations,42)
        expected = verify.reference(path)
        subprocess.run(["javac","-d",str(root),str(Path(__file__).with_name("Java1BRC.java"))],check=True)
        commands = {"eido_baseline":[str(args.baseline.resolve())],
                    "eido_candidate":[str(args.candidate.resolve())],
                    "java":[ "java","-cp",str(root),"Java1BRC"]}
        cases = [(name,mode) for mode in ("sequential","parallel") for name in commands]
        samples = {f"{name}_{mode}":[] for name,mode in cases}
        memory = {key:[] for key in samples}
        def run(name,mode):
            output = root / "output.txt"
            output.unlink(missing_ok=True)
            usage = root / "rss.txt"
            cmd = commands[name]+[mode,str(path),str(output)]
            if Path("/usr/bin/time").exists():
                cmd = ["/usr/bin/time","-f","%M","-o",str(usage)]+cmd
            start = time.perf_counter()
            proc = subprocess.run(cmd,capture_output=True,text=True,timeout=args.timeout)
            elapsed = time.perf_counter()-start
            if proc.returncode != 0 or proc.stdout.strip()!="0":
                raise RuntimeError(f"{name}/{mode}: {proc.returncode}, {proc.stdout}, {proc.stderr}")
            if output.read_bytes()!=expected:
                raise RuntimeError(f"Incorrect output: {name}/{mode}")
            rss = int(usage.read_text().strip()) if usage.exists() else None
            return elapsed,rss
        for name,mode in cases:
            run(name,mode)
        for i in range(args.repeats):
            for name,mode in (cases if i%2==0 else reversed(cases)):
                seconds,rss = run(name,mode)
                key = f"{name}_{mode}"
                samples[key].append(seconds)
                if rss is not None: memory[key].append(rss)
                print(f"{key}: {seconds:.3f}s RSS={rss} KiB",flush=True)
        data = {"rows":None if args.input else args.rows,"stations":None if args.input else args.stations,
                "bytes":path.stat().st_size,"seed":42 if not args.input else None,
                "host":platform.platform(),"java":subprocess.run(["java","-version"],capture_output=True,text=True).stderr.strip(),
                "repeats":args.repeats,"warmups_per_case":1,"java_comparator":"buffered complete-row fast path + fallback; no per-row allocation",
                "measurement":"process-inclusive warm filesystem cache; alternating order; no CPU pinning; output byte-verified after each run; Java default JVM options",
                "cases":{key:{"seconds":values,"median_seconds":statistics.median(values),
                              "rss_kib":memory[key],"median_rss_kib":statistics.median(memory[key]) if memory[key] else None}
                         for key,values in samples.items()}}
        print(json.dumps(data,indent=2))
        if args.results:
            args.results.write_text(json.dumps(data,indent=2)+"\n")
if __name__ == "__main__":
    main()
