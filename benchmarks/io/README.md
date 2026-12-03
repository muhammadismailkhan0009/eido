# Unified I/O characterization

`python3 benchmarks/io/run.py --cli /path/to/eido --output benchmarks/results/io.json`
runs paired sequential and flow workloads with the default GC. Eight iterations
each copy two independent 1 MiB input files and perform a CPU loop. Each run
checks the return checksum and both copied files' SHA-256 contents. The same
runtime configuration is used for both modes; one warmup, randomized order,
five measured runs by default. This is cached-file, process-inclusive wall
time, without fsync; it is not raw device throughput or a latency guarantee.

The 2026-12-01 initial run passed all 10 measured samples (and both warmups).
Medians: sequential 71.53 ms; flow 155.82 ms. The full regression suite was
running concurrently, so this is a contested-load characterization, not an
isolated performance acceptance comparison. No optimization is implied or
authorized by this result. Raw data: ../results/2026-12-01-unified-io.json.

Linux descriptor-lifetime stress:

```sh
eido build benchmarks/io/lifetime/module.yaml -o /tmp/eido-io-lifetime
directory=$(mktemp -d)
printf lifetime > "$directory/test.txt"
/tmp/eido-io-lifetime "$directory/test.txt"
rm -r -- "$directory"
```

This checks 100 cycles of dropped concurrent file-open results, explicit group
closure, bounded text reads and missing-file error handling. The process counts
its own /proc/self/fd entries before and after the loop, with the runtime alive.
Output zero confirms no descriptor-count increase and successful shutdown.
It does not prove a bound on all heap allocations or detect all races.
