# GC reference-descriptor comparison

`trace_descriptors` constructs a live chain of 30,000 objects, then creates
100,000 temporary objects and traverses the retained chain. Each node has
eight scalar fields and one optional nominal reference. The expected output
is 30000.

Build the same fixture with the old all-field trace and with reference-only
descriptors, using the same release compiler and policy. Do not enable the
root-shortening experiment. Compare the resulting executables:

```sh
python3 benchmarks/gc/compare.py /path/to/baseline /path/to/reference_only
```

The runner validates each result and alternates execution order. It times
whole processes, not the GC in isolation. For the 2026-12-05 run, the
pre-change and post-change generated Nim sources, binaries and separate
instrumented sources/binaries were saved in the local ignored
`benchmarks/build/gc-descriptors/` directory. They are local artifacts, not
portable repository dependencies.

The trace instrumentation separately accumulates the count of visited live
objects and the number of descriptors considered in each visited object;
it does not alter the tracing decisions. The old collector checks all nine
descriptors; the new collector visits the one identity-bearing descriptor.

Recorded results: [2026-12-05-gc-reference-descriptors.json](../results/2026-12-05-gc-reference-descriptors.json).
This is a narrow synthetic workload; overlapping wall-clock ranges mean
the measured median difference is preliminary. It does not isolate a
benefit from the behavior language feature.

## Behavior partition shape audit

Run from the repository root:

```sh
nim r --hints:off --path:compiler/src benchmarks/gc/behavior_shape.nim
```

This inspects reachable checked HIR, counts ordinary nominal reference
fields by behavior, and examines direct nominal field writes from the
existing effect analysis. It compares an idealized whole-object rescan
with a rescan of only the behaviors touched by each static callable/type
pair. This assumes a sound remembered-set mechanism and is NOT an
implemented collector, measured runtime workload, or physical-card
comparison. Static fields, raw Storage and synthetic interface boxes
are outside these counts. There is no frequency weighting, accounting for
cross-region references, barrier cost, or proof that a write occurs.

Results on 2026-12-05:

| Project | Reference-bearing classes | Split reference groups | Direct writer/type pairs | Favorable pairs | Hypothetical descriptor visits |
|---|---:|---:|---:|---:|---:|
| Map | 13 | 0 | 6 | 0 | 6 -> 6 |
| Enterprise | 0 | 0 | 0 | 0 | 0 -> 0 |
| 1BRC | 38 | 1 | 17 | 2 | 49 -> 39 |
| Flow | 60 | 1 | 22 | 2 | 90 -> 80 |

The sole split reference-bearing class in these reachable projects is
RuntimeState (dedicated: 1 reference, queues: 5 references). A mandatory
per-object behavior dirty bitmap is not yet justified. A full GC cannot
skip unchanged reachable groups without other reachability information.
Revisit with real mutation traces and a partial/generational collector
before choosing object-, card-, or behavior-level remembered sets.
