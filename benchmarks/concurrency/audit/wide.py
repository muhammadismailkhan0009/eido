#!/usr/bin/env python3
"""Measure growing same-scope fan-out versus independent work, checked results."""
import argparse, json, os, platform, random, resource, statistics, subprocess, time
from pathlib import Path
p=argparse.ArgumentParser()
p.add_argument('--binary',type=Path,required=True)
p.add_argument('--output',type=Path,required=True)
p.add_argument('--repeats',type=int,default=5)
a=p.parse_args()
assert a.repeats>0
cases=[(m,n,w) for m in ['independent','fanout'] for n in [64,256,1024,2048] for w in [1,4]]
samples={f'{m}-{n}-{w}':[] for m,n,w in cases}
rng=random.Random(149)
for r in range(a.repeats+1):
    rng.shuffle(cases)
    for m,n,w in cases:
        t=time.perf_counter();before=resource.getrusage(resource.RUSAGE_CHILDREN)
        proc=subprocess.run([str(a.binary.resolve()),m,str(n),str(w)],capture_output=True,text=True,timeout=60)
        elapsed=time.perf_counter()-t;after=resource.getrusage(resource.RUSAGE_CHILDREN)
        assert proc.returncode==0 and proc.stdout.strip()==str(n),(m,n,w,proc.stdout,proc.stderr)
        if r:
            samples[f'{m}-{n}-{w}'].append({'wall_ms':elapsed*1000,'cpu_ms':1000*(after.ru_utime+after.ru_stime-before.ru_utime-before.ru_stime),'voluntary_cs':after.ru_nvcsw-before.ru_nvcsw,'involuntary_cs':after.ru_nivcsw-before.ru_nivcsw})
    print('repeat',r,flush=True)
medians={k:{metric:statistics.median(s[metric] for s in v) for metric in v[0]} for k,v in samples.items()}
report={'platform':platform.platform(),'affinity':sorted(os.sched_getaffinity(0)),'measurement':'process inclusive, one warmup, randomized order; single old producer, each dependent sink uses it; independent case uses literal 1; both atomically accumulate identical value; no artificial delays','samples':samples,'medians':medians}
a.output.parent.mkdir(parents=True,exist_ok=True)
a.output.write_text(json.dumps(report,indent=2)+'\n')
for k,v in medians.items():print(k,round(v['wall_ms'],2),round(v['cpu_ms'],2),v['voluntary_cs'],flush=True)
