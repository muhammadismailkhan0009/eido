#!/usr/bin/env python3
"""Isolate ordinary Storage overhead without changing production files.

The prior full application was uncommitted, so use the committed native
Storage as a microbenchmark reference, not as a claimed full 1BRC baseline.
The 1BRC experiment removes only packed dispatch from an isolated SDK copy
for a workload known not to use packed Storage. Never ship this variant.
"""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
NATIVE = ROOT / "stdlib/native/nim"
spec = importlib.util.spec_from_file_location("verify", ROOT / "examples/one_billion_rows/verify.py")
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)

MICRO = """
import std/[os, strutils, times]
import eido_storage
proc run(storage: EidoStorage[int8], n: int64): int64 {.noinline.} =
  var state = 17'u64
  for i in 0..<n:
    state = state * 1664525'u64 + 1013904223'u64
    let index = int64(state and 65535'u64)
    let x = eidoStorageRead(storage,index)
    eidoStorageWrite(storage,index,cast[int8](uint8((state shr 24) and 255'u64)))
    result += int64(x)
var raw = eidoStorageAllocateRaw(65536,1)
let n = parseBiggestInt(paramStr(1))
let start = cpuTime()
let checksum = run(raw,n)
echo sizeof(raw), " ", cpuTime()-start, " ", checksum
eidoStorageRelease(raw)
"""

def cmd(args, **kw):
    subprocess.run(args, cwd=ROOT, check=True, **kw)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("--rows", type=int, default=500000)
    parser.add_argument("--repeats", type=int, default=3)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    cli = args.cli.resolve()
    with tempfile.TemporaryDirectory(prefix="eido-storage-audit-") as tmp:
        tmp = Path(tmp)
        old = tmp / "old"; old.mkdir()
        (old/"eido_storage.nim").write_bytes(subprocess.check_output(
            ["git","show","b1f3be9:stdlib/native/nim/eido_storage.nim"],cwd=ROOT))
        current = tmp/"current"
        shutil.copytree(NATIVE,current)
        bypass = tmp/"no_dispatch"
        shutil.copytree(NATIVE,bypass)
        p = bypass/"eido_storage.nim"
        s = p.read_text()
        discriminator = "storage.strideBytes < 0" if "bitMetadata: uint32" in s else "storage.packedWidth != 0"
        for snippet in [
            '  if storage.packedWidth != 0:\n    raise newException(ValueError, "packed Storage has no byte slot address")\n',
            '  if storage.packedWidth != 0: return readPackedValue(storage,index)\n',
            '  if storage.packedWidth != 0:\n    writePackedValue(storage,index,value)\n    return\n',
        ]:
            snippet = snippet.replace("storage.packedWidth != 0", discriminator)
            assert snippet in s
            s=s.replace(snippet,"",1)
        p.write_text(s)
        source = tmp/"micro.nim"; source.write_text(MICRO)
        micro = {}
        for name,path in [("committed",old),("current",current),("dispatch_removed",bypass)]:
            out=tmp/("micro_"+name)
            cmd(["nim","c","-d:release","--hints:off",f"--path:{path}",f"--nimcache:{tmp/('cache_'+name)}",f"-o:{out}",str(source)])
            micro[name]={"descriptor_bytes":None,"samples":[]}
        input_path=tmp/"input.txt"
        verify.generate(input_path,args.rows,413,42)
        expected=verify.reference(input_path)
        variants={}
        for name,path in [("current",current),("dispatch_removed",bypass)]:
            binary=tmp/("app_"+name)
            cmd([str(cli),"build","examples/one_billion_rows/module.yaml","-o",str(binary)],
                env={**os.environ,"EIDO_NATIVE_NIM_PATH":str(path)})
            variants[name]=binary
        # Run alternating order, identical input, no concurrent measurements.
        checksums=set()
        for rep in range(args.repeats):
            for name in (list(micro) if rep%2==0 else list(reversed(micro))):
                size, seconds, checksum=subprocess.check_output([str(tmp/("micro_"+name)),"50000000"],text=True).split()
                checksums.add(checksum)
                micro[name]["descriptor_bytes"]=int(size)
                micro[name]["samples"].append(float(seconds))
        assert len(checksums)==1
        for v in micro.values(): v["median_cpu_s"]=statistics.median(v["samples"])
        timings={name:{mode:[] for mode in ("sequential","parallel")} for name in variants}
        for rep in range(args.repeats):
            for name in (list(variants) if rep%2==0 else list(reversed(variants))):
                for mode in ("sequential","parallel"):
                    out=tmp/f"{rep}-{name}-{mode}.out"
                    elapsed=verify.run(variants[name],input_path,out,mode)
                    assert out.read_bytes()==expected
                    timings[name][mode].append(elapsed)
        result={"rows":args.rows,"repeats":args.repeats,"micro":micro,
                "1brc_samples":timings,
                "1brc_median_s":{name:{mode:statistics.median(vals) for mode,vals in modes.items()} for name,modes in timings.items()},
                "limitations":"No exact pre-representation application snapshot; microbenchmark reference is committed native Storage. Dispatch-removed variant is experimental, not safe for packed data. No thermal/frequency control. Process-inclusive application time."}
        args.output.write_text(json.dumps(result,indent=2)+"\n")
        print(json.dumps(result,indent=2),flush=True)

if __name__=="__main__":
    main()
