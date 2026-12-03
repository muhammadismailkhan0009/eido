#!/usr/bin/env python3
"""Audit-only instrumented copy of generated Nim; timings are diagnostic, not benchmarks."""
import argparse, json, re, shutil, subprocess, tempfile, pathlib, os
P=argparse.ArgumentParser()
P.add_argument('generated',type=pathlib.Path)
P.add_argument('--native',type=pathlib.Path,required=True)
P.add_argument('--output',type=pathlib.Path,required=True)
P.add_argument('--type-counts',action='store_true',help='count generated allocation helpers by concrete type')
P.add_argument('--case',action='append',default=[],help='restrict to named case, e.g. flow-tiny-4')
a=P.parse_args()
events=['gc_allocate','gc_collect','gc_rebuild','gc_roots','gc_trace','gc_sweep','heap_region','root_enter','root_leave','root_update','root_refill','world_slow','world_pause','world_resume','scope_open','scope_finish','task_publish','task_execute','task_ready','dependency_lookup','dependency_visible','queue_push','queue_pop','queue_remove','scope_find','execution_find','flow_demand','flow_ready_value','scheduler_acquire','scheduler_release','scheduler_notify','scheduler_wait','policy_notify','policy_wait','memory_lock','world_retry']
def allocation_label(name):
    m=re.fullmatch(r'eido_allocate_(?:nominal|generic)_((?:[0-9A-F]{2}_)*[0-9A-F]{2})',name)
    if m:
        return 'alloc:'+bytes.fromhex(m[1].replace('_',' ')).decode()
    return None

if a.type_counts:
    for m in re.finditer(r'^proc (eido_allocate_\w+)\(',a.generated.read_text(),re.M):
        label=allocation_label(m[1])
        if label and label not in events:events.append(label)
timed={'gc_collect','gc_rebuild','gc_roots','gc_trace','gc_sweep','scheduler_acquire','memory_lock'}
def instrument(source, native=False):
    lines=source.splitlines(keepends=True)
    found={}
    for i,line in enumerate(lines):
        match=re.match(r'(\s*)proc (\w+)\*?\(',line)
        if not match or not line.rstrip().endswith('='):continue
        indent,name=match.groups()
        owner=''
        method=''
        m=re.match(r'eido_method_\d+_(?:nominal|generic)_((?:[0-9A-F]{2}_)+[0-9A-F]{2})_(\w+)$',name)
        if m:
            owner=bytes.fromhex(m[1].replace('_',' ')).decode().split('<')[0].split('.')[-1]
            method=m[2]
        key={
            ('ManagedGcRuntime','allocate'):'gc_allocate',('ManagedGcRuntime','collect'):'gc_collect',
            ('ManagedGcRuntime','rebuildIndex'):'gc_rebuild',('ManagedGcRuntime','markRoots'):'gc_roots',
            ('ManagedGcRuntime','trace'):'gc_trace',('ManagedGcRuntime','sweep'):'gc_sweep',
            ('ManagedHeapAllocator','acquireRegion'):'heap_region',('MemoryValueRegistry','take'):'root_enter',
            ('MemoryValueRegistry','leave'):'root_leave',('MemoryValueRegistry','update'):'root_update',
            ('MemoryValueRegistry','refill'):'root_refill',('FlowScopes','open'):'scope_open',
            ('FlowScopes','finish'):'scope_finish',('TaskSubmission','publish'):'task_publish',
            ('TaskCell','execute'):'task_execute',('TaskCell','ready'):'task_ready',
            ('ScopeState','findTask'):'dependency_lookup',('ScopeState','findVisibleTask'):'dependency_visible',
            ('WorkQueue','push'):'queue_push',('WorkQueue','pop'):'queue_pop',('WorkQueue','remove'):'queue_remove',
            ('ScopeRegistry','find'):'scope_find',('ExecutionRegistry','find'):'execution_find',
            ('FlowOps','demand'):'flow_demand',('FlowOps','readyValue'):'flow_ready_value',
        }.get((owner,method))
        key=key or {'eidoWorldBoundarySlow':'world_slow','eidoWorldPauseLocked':'world_pause',
                     'eidoWorldResumeLocked':'world_resume',
                     'eido_native_method_NativeScheduler_acquire':'scheduler_acquire',
                     'eido_native_method_NativeScheduler_release':'scheduler_release',
                     'eido_native_method_NativeScheduler_notifyChange':'scheduler_notify',
                     'eido_native_method_NativeScheduler_waitChange':'scheduler_wait',
                     'eido_native_method_NativeScheduler_notifyPolicy':'policy_notify',
                     'eido_native_method_NativeScheduler_waitPolicy':'policy_wait'}.get(name)
        if a.type_counts and not key:key=allocation_label(name)
        if key:
            j=events.index(key); found[key]=found.get(key,0)+1
            pad=indent+'  '
            lines[i]+=pad+f'auditHit({j})\n'
            if key in timed:
                lines[i]+=pad+f'let auditStarted = auditNow()\n'+pad+f'defer: auditTime({j}, auditNow() - auditStarted)\n'
        # Native memory lock is single-line; instrument below separately.
    s=''.join(lines)
    if native:
        old='proc eido_native_method_NativeMemoryLocal_lock*() = acquire(memoryPublicationLock)'
        assert old in s
        s=s.replace(old,'proc eido_native_method_NativeMemoryLocal_lock*() =\n    auditHit(34)\n    let auditStarted = auditNow()\n    acquire(memoryPublicationLock)\n    auditTime(34, auditNow() - auditStarted)')
        # Correct index from table, rather than assuming it.
        s=s.replace('auditHit(34)','auditHit('+str(events.index('memory_lock'))+')').replace('auditTime(34,','auditTime('+str(events.index('memory_lock'))+',')
        found['memory_lock']=1
    else:
        needle='    sleep(0)\n    acquire(eidoPolicyLock)'
        assert needle in s
        s=s.replace(needle,'    auditHit('+str(events.index('world_retry'))+')\n'+needle)
        found['world_retry']=1
    pre='proc auditHit(i: cint) {.importc, cdecl, raises: [], gcsafe.}\nproc auditNow(): uint64 {.importc, cdecl, raises: [], gcsafe.}\nproc auditTime(i: cint, ns: uint64) {.importc, cdecl, raises: [], gcsafe.}\n'
    return pre+s,found

with tempfile.TemporaryDirectory(prefix='eido-flow-audit-') as tmp:
    t=pathlib.Path(tmp)
    shutil.copytree(a.native,t/'native')
    src=a.generated.read_text()
    gen,found=instrument(src)
    path=t/'native/eido_native_concurrency.nim'
    native,found_native=instrument(path.read_text(),True)
    path.write_text(native)
    # Fixed array of per-thread counters; registration is atomic once per thread.
    names=','.join(json.dumps(x) for x in events)
    (t/'audit.c').write_text(f'''
#include <stdint.h>
#include <stdio.h>
#include <time.h>
#include <stdatomic.h>
#define N {len(events)}
struct row {{uint64_t c[N], ns[N];}} __attribute__((aligned(64)));
static struct row rows[128];
static _Atomic unsigned next;
static _Thread_local struct row *r;
static struct row *get(void) {{if (!r) {{unsigned i=atomic_fetch_add(&next,1); if(i>=128) __builtin_trap(); r=&rows[i];}} return r;}}
void auditHit(int i) {{get()->c[i]++;}}
uint64_t auditNow(void) {{struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return (uint64_t)t.tv_sec*1000000000+t.tv_nsec;}}
void auditTime(int i,uint64_t ns) {{get()->ns[i]+=ns;}}
__attribute__((destructor)) static void report(void) {{
 const char *names[N]={{{names}}};
 for(int j=0;j<N;j++) {{uint64_t c=0,ns=0;for(unsigned i=0;i<atomic_load(&next);i++){{c+=rows[i].c[j];ns+=rows[i].ns[j];}}fprintf(stderr,"AUDIT %s %llu %llu\\n",names[j],(unsigned long long)c,(unsigned long long)ns);}}
}}
''')
    (t/'profile.nim').write_text('{.compile: "audit.c".}\n'+gen)
    print('instrumented',found|found_native,flush=True)
    subprocess.run(['nim','c','-d:release','--threads:on','--hints:off','--parallelBuild:4','--path:'+str(t/'native'),'--nimcache:'+str(t/'cache'),'-o:'+str(t/'profile'),str(t/'profile.nim')],check=True,timeout=180)
    def kernel(n):
        q,r=divmod(n,7);return q*28+r*(r+1)//2
    cases=[('seq','tiny',4,1600),('flow','tiny',1,1600),('flow','tiny',4,1600),('tasks','tiny',4,1600),('chain','chain',4,850),('seq','alloc',4,16*kernel(2000)),('flow','alloc',1,16*kernel(2000)),('flow','alloc',4,16*kernel(2000)),('flow','large',4,32*kernel(5000000)),('nested','medium',4,32*kernel(1000000))]
    result={'method':'temporary generated-source instrumentation; summed thread elapsed times overlap and instrumentation perturbs them; no production changes','sites':found|found_native,'cases':{}}
    for mode,size,w,expected in cases:
        key=f'{mode}-{size}-{w}'
        if a.case and key not in a.case:continue
        p=subprocess.run([str(t/'profile'),mode,size,str(w)],capture_output=True,text=True,timeout=40)
        assert p.returncode==0 and p.stdout.strip()==str(expected),(p.stdout,p.stderr)
        counts={m[1]:{'count':int(m[2]),'sum_ns':int(m[3])} for m in re.finditer(r'AUDIT (\S+) (\d+) (\d+)',p.stderr)}
        assert len(counts)==len(events),p.stderr
        key=f'{mode}-{size}-{w}'; result['cases'][key]=counts
        print(key,{k:v['count'] for k,v in counts.items() if k in ['gc_allocate','gc_collect','root_enter','scheduler_acquire','scheduler_notify','world_retry','task_ready','task_publish','memory_lock']},flush=True)
    assert result['cases'], 'no matching cases'
    a.output.parent.mkdir(parents=True,exist_ok=True)
    a.output.write_text(json.dumps(result,indent=2)+'\n')
