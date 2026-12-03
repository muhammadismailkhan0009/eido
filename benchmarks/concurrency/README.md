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


## Structured flow matrix (2026-11-29)

`python3 benchmarks/concurrency/flow_matrix.py --cli /path/to/release/eido --output report.json`
builds a single GC-default release executable and runs 11 workload groups with
one warmup and five measured repetitions per configuration. Sequential and
concurrent cases use the same runtime configuration; timings include process and
runtime startup/shutdown. Result checks precede timing acceptance. The TCP cases
use a local threaded Python echo server (fixed loopback port 35673); the delayed
case adds 15 ms server-side response latency, not an Eido sleep. All Eido
workloads are sleep-free. Raw samples and medians are stored in
`benchmarks/results/2026-11-29-flow-matrix.json`.

Linux i5-1135G7 (4 physical cores, 8 logical CPUs), powersave governor,
ordinary desktop load, no exclusive CPU isolation: 67 configurations,
335 measured successful runs, zero failures. At four CPU workers, compared
with sequential execution using the same runtime configuration:

| Workload | Sequential ms | Flow ms | Speedup |
|---|---:|---:|---:|
| 32M arithmetic iterations | 126.82 | 52.30 | 2.43x |
| 160M arithmetic iterations | 574.15 | 226.73 | 2.53x |
| 800 small calls (100 iterations each) | 2.17 | 49.31 | 0.044x |
| 1600 tiny calls (one iteration each) | 1.75 | 109.04 | 0.016x |
| 16 allocation-heavy calls (32K objects) | 64.97 | 70.82 | 0.92x |
| 50 chains of 16 dependent increments | 1.93 | 90.33 | 0.021x |
| Fan-in tree, 32M arithmetic iterations | 115.60 | 57.73 | 2.00x |
| Nested flows, 32M arithmetic iterations | 125.52 | 56.84 | 2.21x |
| 32 immediate TCP round trips | 6.53 | 11.67 | 0.56x |
| 32 TCP round trips, 15ms server latency | 510.76 | 72.59 | 7.04x |
| Mixed delayed TCP and arithmetic | 359.31 | 72.36 | 4.97x |

The direct Tasks API is included for five arithmetic/allocation groups, not
all groups. At four workers it takes 55.31 ms for medium CPU work and 213.13
ms for large CPU work, versus flow at 52.30 and 226.73 ms respectively.
Small and dependent tasks have significant scheduling overhead; the matrix
does not isolate GC, locking, allocations or dependency lookup costs.
The measurements demonstrate overlap/scaling on these workloads, not universal
speedup, cross-platform acceptance, or a complete performance characterization.
