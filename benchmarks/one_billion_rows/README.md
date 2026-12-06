# Reproducible 1BRC A/B comparison

`Java1BRC.java` implements the same buffered byte scan, complete-row fast path and boundary fallback, bounded open-addressed table, integer-tenths aggregation and four-way parallel partitioning. No per-row allocation, mmap, challenge-specific native routine or tuned JVM flags. Java compilation, dataset generation and independent Python reference are outside timed runs. Each executable process includes startup, input reading, aggregation, merging, sorting and output. Every output is checked; GNU time peak RSS is recorded where available. One warmup per case, alternating ordering, no CPU pinning.

From the repository root, using saved pre-P6 and post-P6 release executables:

```sh
python3 benchmarks/one_billion_rows/compare.py --baseline benchmarks/build/1brc-p6/baseline --candidate benchmarks/build/1brc-p6/optimized --rows 1000000 --repeats 3 --results benchmarks/results/1brc-local.json
```

The local baseline predates the P5/P6 changes but includes the earlier uncommitted P2-P4 and Map work; it is not identical to the behavior-only HEAD. Both Eido builds use the bundled managed policy and release Nim backend. The ignored build directory contains the local baseline, generated Nim and gprof evidence. Initial kernel-only results and final complete-row results are stored separately. Do not compare the initial Java state-machine comparator with final fast-path Java as if the implementations were unchanged.

The 1M result is a startup-inclusive small workload, not evidence that Eido beats a tuned 1BRC implementation or Java at a billion rows. Increase `--rows` or provide `--input` for scaling experiments. The independent Python reference requires extra time on large datasets.
