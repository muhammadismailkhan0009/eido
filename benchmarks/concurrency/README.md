# Concurrency smoke benchmarks

Build the current Eido CLI using the normal project build and run from the
repository root:

    python3 benchmarks/concurrency/run.py --cli ./eido --repeats 5 --output /tmp/concurrency.json

The driver builds normal release executables for the selected memory policies,
checks every workload result, warms up once, shuffles serial measurements with
a fixed seed, records raw wall-clock samples and executable hashes, and obtains
generated continuation sizes with an independent compile-only sizeof probe.
It includes 200,000 direct calls; 128 sequential spawn/join pairs; 1,024 yields;
128 concurrent 10 ms sleeps; 128 rendezvous transfers; equal-work CPU tasks on
one/four workers; mutex contention on one/four workers; and a loopback mixed
TCP/CPU fixture with one compute worker and one blocking worker.

The first Linux measurements are smoke samples, not stable performance
acceptance: three unpinned samples per case, while other regression builds were
running, from the implementation immediately before lexical root clearing was
added. Results include process startup and shutdown and do not isolate
scheduler or collector costs. No external baseline or statistically defensible
scalability claim is made. Existing Storage comparisons remain separate.

See the two 2026-11-27-concurrency-*-smoke.json files in benchmarks/results.
The GC CPU1 and CPU4 medians were both about 1.06 s; these data do not
demonstrate multicore speedup. The RC implementation uses recount/sweep and
was particularly expensive for repeated yields in this sample.

## Paired GC comparison

GC is the only bundled benchmark policy. Historical RC measurements remain archived.
Use preserved pre-change and current CLI executables:

    python3 benchmarks/concurrency/compare.py --baseline /path/to/old/eido --candidate /path/to/new/eido --repeats 5 --output /tmp/paired.json

The Linux driver compiles identical workload sources with each embedded SDK,
checks every result, selects up to four distinct physical cores, warms up once,
shuffles paired measurements and captures wall time, CPU time and peak RSS.
Additional workloads isolate direct and non-suspending arithmetic, allocation
churn at 1/2/4 workers and non-suspending spawn/join; a native Nim arithmetic
reference is not a complete equivalent managed runtime. Measurements include
process startup, and no fixed CPU frequency or statistical confidence guarantee
is made. Run without competing builds or workloads. See the dated paired JSON
files and docs/features/concurrency.md for acceptance findings.

Final paired results: `benchmarks/results/2026-11-28-concurrency-gc-paired.json`.
The initial pre-polling run is retained separately (`-initial.json`). Pure
arithmetic is close to native after bounded safepoint polling, while allocation
churn and mixed TCP regress; overall performance acceptance remains open.

For a preserved pre-minimal-API CLI, use compare.py --legacy-baseline-join: the driver makes temporary copies of the baseline workload/TCP fixture and translates only completion-only .task.wait()/waitFor() calls back to their former join()/joinFor() spellings. Work and checksums are unchanged; the report records this compatibility adaptation.
