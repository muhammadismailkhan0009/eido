#!/usr/bin/env python3
"""Paired release benchmark of the explicit flow surface. No sleeps in Eido workloads."""
import argparse, json, os, platform, random, socketserver, statistics, subprocess, threading, time
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
PARSER = argparse.ArgumentParser(description=__doc__)
PARSER.add_argument('--cli', type=Path, required=True)
PARSER.add_argument('--binary', type=Path, default=Path('/tmp/eido-flow-matrix'))
PARSER.add_argument('--repeats', type=int, default=5)
PARSER.add_argument('--output', type=Path, required=True)
PARSER.add_argument('--skip-build', action='store_true')
args=PARSER.parse_args()
if args.repeats < 1: PARSER.error('positive repeat count required')
binary=args.binary.resolve()
if not args.skip_build:
    subprocess.run([str(args.cli.resolve()),'build',str(ROOT/'benchmarks/concurrency/flow_matrix/module.yaml'),'-o',str(binary)],check=True,timeout=240)
class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        data=self.request.recv(1)
        if data:
            if self.server.delay: time.sleep(self.server.delay)
            self.request.sendall(data)
class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address=True
    daemon_threads=True
def kernel(n):
    q,r=divmod(n,7)
    return q*28+r*(r+1)//2
groups=[
 ('cpu-medium','medium',32*kernel(1000000),['seq','flow','tasks'],[1,2,4],0),
 ('cpu-large','large',32*kernel(5000000),['seq','flow','tasks'],[1,2,4],0),
 ('cpu-small','small',800*kernel(100),['seq','flow','tasks'],[1,4],0),
 ('cpu-tiny','tiny',1600,['seq','flow','tasks'],[1,4],0),
 ('allocation','alloc',16*kernel(2000),['seq','flow','tasks'],[1,2,4],0),
 ('chain','chain',50*17,['chainseq','chain'],[1,4],0),
 ('fan-in','medium',32*kernel(1000000),['fanseq','fan'],[1,2,4],0),
 ('nested','medium',32*kernel(1000000),['nestedseq','nested'],[1,2,4],0),
 ('tcp-immediate','tcp',32*71,['tcpseq','tcp'],[1,4],0),
 ('tcp-latency','tcp',32*71,['tcpseq','tcp'],[1,4],0.015),
 ('mixed-tcp-cpu','tcp',16*71+16*kernel(1000000),['mixedseq','mixed'],[1,4],0.015),
]
report={'platform':platform.platform(),'cpu':platform.processor(),'logical_cpus':os.cpu_count(),'affinity':sorted(os.sched_getaffinity(0)) if hasattr(os,'sched_getaffinity') else None,'build':'release, default GC; same executable and runtime setup','measurement':'wall clock including runtime startup/shutdown; one warmup per case; random order per repeat; server is external loopback TCP echo, optional 15ms server delay; Eido contains no sleep','repeats':args.repeats,'groups':{},'failures':[]}
rng=random.Random(7919)
def save():
    args.output.parent.mkdir(parents=True,exist_ok=True)
    args.output.write_text(json.dumps(report,indent=2)+'\n')
for label,size,expected,modes,workers,delay in groups:
    cases=[(m,w) for m in modes for w in workers]
    samples={f'{m}-{w}':[] for m,w in cases}
    failed=set()
    server=None
    if 'tcp' in label:
        server=Server(('127.0.0.1',35673),Handler);server.delay=delay
        thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
    try:
        for r in range(args.repeats+1):
            rng.shuffle(cases)
            for mode,w in cases:
                key=f'{mode}-{w}'
                if key in failed: continue
                try:
                    t=time.perf_counter()
                    proc=subprocess.run([str(binary),mode,size,str(w)],capture_output=True,text=True,timeout=30)
                    elapsed=time.perf_counter()-t
                    if proc.returncode or proc.stdout.strip()!=str(expected):
                        raise RuntimeError(f'exit={proc.returncode}, stdout={proc.stdout!r}, stderr={proc.stderr!r}, expected={expected}')
                    if r: samples[key].append(elapsed)
                except Exception as e:
                    failed.add(key);report['failures'].append({'group':label,'case':key,'error':str(e)});print('FAIL',label,key,str(e),flush=True)
        med={k:statistics.median(v) for k,v in samples.items() if len(v)==args.repeats}
        report['groups'][label]={'expected':expected,'samples_seconds':samples,'median_seconds':med,'speedup_vs_matching_sequential':{k:med.get(f'{modes[0]}-{k.rsplit("-",1)[1]}',0)/v for k,v in med.items()}}
        print(label, {k:round(v*1000,2) for k,v in med.items()},flush=True);save()
    finally:
        if server:server.shutdown();server.server_close()
print('FAILURES',len(report['failures']),flush=True)
raise SystemExit(bool(report['failures']))
