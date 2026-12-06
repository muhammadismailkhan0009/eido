# One Billion Row Challenge — Eido example

A correctness-first implementation of [1BRC](https://1brc.dev/): stream
`station;temperature\n` records and produce sorted per-station
minimum/mean/maximum temperatures. All processing is ordinary Eido, including
the existing built-in `flow` form, with no example-specific native code.

## Read the code

| File | Purpose |
| --- | --- |
| Main.eido | CLI arguments, input metadata, sequential/parallel selection |
| Aggregation.eido | Sequential orchestration and four independent flow tasks, merge and cleanup |
| Scan.eido | Buffered file scan, byte-range ownership and measurement parsing |
| Stations.eido | Worker-local bounded hash table, exact integer-tenths statistics |
| Sort.eido | Bottom-up merge sort over occupied station slots |
| Output.eido | Sorted output, exact mean rounding, resource-managed file writer |
| ByteCompatibility.eido | Temporary digit conversions and coarse byte hashing using existing Eido operations |
| verify.py | Independent Python reference, deterministic fixtures and benchmark driver |

## Build and run

From the repository root with the usual Nim toolchain:

```sh
nim c -d:release --hints:off --path:compiler/src -o:eido tools/cli/src/eido.nim
./eido check examples/one_billion_rows/module.yaml
./eido build examples/one_billion_rows/module.yaml -o /tmp/eido-1brc
printf 'Berlin;1.0\nAachen;-1.0\nBerlin;2.1\n' > /tmp/measurements.txt
/tmp/eido-1brc sequential /tmp/measurements.txt /tmp/1brc-sequential.txt
/tmp/eido-1brc parallel /tmp/measurements.txt /tmp/1brc-parallel.txt
cat /tmp/1brc-parallel.txt
```

Expected file content: `{Aachen=-1.0/-1.0/-1.0, Berlin=1.0/1.6/2.1}`.
The Eido program prints its integer status (0 for success), rather than
writing results to stdout. Result paths must be new: existing files are
never truncated. On a write failure, a partial new result file may remain.
For the executable's usual integer-main convention, inspect the printed
status rather than assuming it becomes the process exit code.

## Verification

```sh
python3 examples/one_billion_rows/verify.py /tmp/eido-1brc --rows 1000000
python3 examples/one_billion_rows/verify.py /tmp/eido-1brc --rows 100000 --stations 10000
python3 examples/one_billion_rows/verify.py /tmp/eido-1brc --input /path/to/measurements.txt --timeout 7200
```

To generate a full billion-row synthetic input, use `--rows 1000000000`
with `--workdir /path/with/sufficient/disk` and an appropriate `--timeout`.
This requires substantial space (roughly 19.4 GB with default synthetic
names) and time. The driver validates all output byte-for-byte before
reporting elapsed executable time. Data generation and Python reference
calculation are excluded from Eido timing. The driver deletes temporary
inputs/results after completion; an existing input is never removed.

## Algorithm and limitations

- 64 KiB reads and 100-byte station-name scratch; each partition opens its
  own handle, skips the partial initial row, and finishes the last owned row.
  Input must remain unchanged while processing. LF and an optional missing
  final LF are supported; CRLF and non-challenge numeric forms are not.
- Open addressing (32,768 slots per table, enough for the challenge's 10,000
  distinct names). Names are copied once per table; no per-row allocation.
  The example explicitly owns and releases Storage on normal/status-error
  paths. Fatal runtime traps terminate the program; no claim of general
  exception-safe cleanup. Up to four approximately 4.6 MB tables, plus
  scan buffers, sorting scratch and runtime overhead; this is storage
  capacity, not measured RSS.
- Signed integer tenths throughout, with minimum/maximum and sum/count;
  exact nearest-tenth rounding with ties toward positive infinity.
- Sort names by unsigned UTF-8 bytes (equivalent to Unicode scalar order
  for valid UTF-8). This can differ from Java's UTF-16 order for supplementary
  code points versus certain BMP characters. Assumes valid UTF-8 input;
  does not implement full UTF-8 validation.
- Not a general-purpose hash map; hashing now uses the full unsigned byte
  pattern through Bits<Byte>.toBits and verifies full equality.
  Adversarial collisions can degrade performance. Table capacity bounds the
  supported distinct-name count. No mmap, SIMD, unsafe native accelerators,
  scheduler optimization or language changes.

## Language feedback

The first practical gaps are a reusable hash map, byte-to-integer and checked
integer-to-byte conversion, byte-oriented text/line processing, generic sorting,
and standard output/formatting. The local example helpers intentionally expose
these gaps rather than hiding them behind new challenge-specific native APIs.
Primitive conversion and standard library API design should be considered
separately after reviewing the example. No metaprogramming work was resumed.

## Initial measurements (2026-12-02)

Intel Core i5-1135G7, Linux, four compute workers, four blocking workers.
Single process-inclusive samples, generated input, no controlled cache
isolation or RSS measurement. All outputs independently verified.

| Rows | Stations | Sequential | Parallel |
| ---: | ---: | ---: | ---: |
| 1,000,000 | 413 | 1.828 s | 1.372 s |
| 100,000 | 9999 | 0.577 s | 0.458 s |
| 10,000,000 | 413 | 18.262 s | 12.362 s |

The earlier insertion-sort implementation took 11.653/12.420 s on the
100k-row high-cardinality fixture; the example now uses merge sort.
Raw measurements: `benchmarks/results/2026-12-02-1brc.json`.
No full billion-row execution, non-Linux run, or full compiler regression
was performed in this example-only change.

## Numeric representation checkpoint

ByteCompatibility.eido now delegates digit conversion and hashing to Convert
and Bits. All edge fixtures and both execution modes on 10M rows passed.
Single-sample sequential/parallel time before numeric changes: 18.262/12.362 s;
first refactor: 24.748/15.029 s; after lossless widening fast path: 22.705/14.269 s.
These are not a controlled paired benchmark; descriptor growth and conversion
paths need profiling before any performance conclusion. Raw measurements are
in benchmarks/results/2026-12-02-1brc-representations.json. No full 1B run.

## Storage compaction follow-up (2026-12-03)

Paired identical 1M-row inputs, three samples each: 72-byte descriptor
2.252/1.292 s, compact 40-byte descriptor 1.884/1.244 s sequential/parallel.
All outputs and the edge/100k-row verification passed. Dispatch-only ablation
had negligible application impact. Original pre-representation full workload
comparison remains uncontrolled. See benchmarks/results/2026-12-03-1brc-compact-storage.json
and 2026-12-03-storage-representation-audit.json. Full billion run outstanding.

## P6 performance checkpoint

The scan now hashes during parsing and uses static borrowed-Storage aggregation kernels while the owning Stations object remains rooted. Complete rows are parsed directly in the read buffer; the bounded scratch/state-machine fallback handles chunk and partition boundaries and missing final LF. Station comparisons use the general checked Byte Storage range comparison. No workload-specific native processing or unsafe bounds bypass was added.

Compare Eido binaries against the equivalent buffered Java implementation using `benchmarks/one_billion_rows/compare.py`. Results in `benchmarks/results/2026-12-05-1brc-p6-final-million.json` record three process-inclusive, warm-cache, unpinned runs per mode, with independently verified output. Java JVM startup is included; this is not a leaderboard comparison or a full billion-row result.

The native range-comparison algorithm was subsequently removed. The same call sites now use the Eido SDK implementation; previously recorded native-equality performance numbers describe the earlier build, not the current one.
