# Stabilization audit — 2026-11-29

Scope: the uncommitted metaprogramming, callable, syntax SDK and concurrency
integration work following HEAD 5f65406. No commit.

## Audit and fixes

- The existing trust boundary, staged expansion, ordinary semantic reanalysis,
  scope binding, nominal ownership and callable restrictions remain in force.
  Fixed speculative type parsing swallowing grammar ambiguity/budget failures,
  bounded type-tree cloning, and capped serialized recipe cache retention at
  16 MiB per worker. Worker output is isolated from LSP JSON-RPC streams;
  excessive logging can still exhaust the request timeout.
- Explicit editor trust is provided through initializationOptions.trustedSyntaxModules.
  VS Code uses user-level eido.syntax.trustedModules and requires trusted
  workspaces. Manifest activation alone never grants execution trust.
  The LSP reuses exact project/trust snapshots for semantic requests.
  Formatting in extension-enabled files preserves custom token adjacency and
  adjusts indentation only. Full syntax-specific formatting and source maps
  are future work. VS Code JavaScript passed node --check; no interactive
  VS Code host test was performed.
- Function reference selectors reserve zero and dispatch using balanced HIR
  comparisons. All compatible targets remain visible to reachability,
  effects and CPS. Worker executable caching keys on lowered worker source,
  bridge, known toolchain/environment/configuration and native SDK inputs,
  rather than compiler executable identity alone. Transitive custom toolchain
  dependencies are not exhaustively fingerprinted.
- Fixed target-vs-host path separators during compile-time SDK embedding and
  platform executable suffixes for cached compiler phases. Procedure-doc audit
  excludes generated triple-quoted target source, not actual Nim declarations.

## Verification

Full Linux nimble test: 376/376 selectors passed (355 compiler/feature,
21 integration), 830.62 s execution. Includes 19/19 LSP integration tests.
Later portability and worker-cache edits received targeted verification:
5/5 loader, 7/7 manifest, 5/5 embedded SDK integration (GC and RC),
native combined SDK program returned 48. Linux/Windows x86-64 and
macOS ARM64 compiler type checks passed, as did Windows/macOS checks of
the worker bridge and generated SDK program. No Windows/macOS native
linking or execution was performed. Full regression ran on the earlier
stabilization snapshot, not a fresh rebuild after every final edit.

## Benchmarks

Reports under benchmarks/results:
- 2026-11-29-callable-dispatch.json: 5M invocations, five paired repeats,
  identical checksums. Before/after median ms, last selector:
  1 target 5.52/5.08; 8 targets 6.32/6.82;
  32 targets 48.93/35.61; 64 targets 173.62/87.13.
  Ambient load included other tests; this is not general pointer-call
  performance or a clean acceptance benchmark.
- 2026-11-29-stabilization-memory.json: memory/Storage/layout suite completed.
- 2026-11-29-stabilization-standard.json: STREAM and malloc-large benchmark
  suite completed with its audit checks.
- 2026-11-29-stabilization-concurrency.json: GC 18/18 workloads completed;
  RC 13/18. Initial RC pure1 timed out at 120 s; three isolated attempts
  also exceeded 20 s while consuming CPU. Retry with 12 s limit recorded
  mixed-tcp, pure1, pure2, pure4 and alloc1 timeouts. No invented timings.
  The current RC policy recounts/sweeps at stable boundaries; the cost is a
  plausible contributor, not a proven diagnosis of every timeout. No
  reclamation semantics were relaxed. Runner now supports timeout and
  continue-on-error, retaining partial results and returning failure status.

## Acceptance blockers

The historical RC stress-performance failures motivated removal of that policy. Native Windows/macOS
execution and isolated performance reruns are required. Full arbitrary
hygiene/quotation, typed nominal elaboration, block-bodied/nested typed
closures, custom formatting/provenance, and sandboxing of native workers
remain outside the implemented subset. This is not a security audit that
proves arbitrary extensions safe. Authorization is based on explicit provider
names, not a content digest pinned by the user.

**Policy update (2026-11-29):** the bundled reference-counting policy has been
removed. GC is the sole bundled automatic policy. Earlier RC test and benchmark
results above are historical; custom policy support remains available.

RC removal verification: aggregate compiler suite type-check, five loader
tests, seven manifest tests, removed-policy rejection, five SDK syntax
integration tests, and native concurrency task integration passed. Earlier
full regression and benchmarks precede removal; no full post-removal
regression run is claimed.

## GC-only acceptance follow-up

The complete post-removal `nimble test` run passed 375/375 selectors
(354 compiler/feature, 21 integration), with 313.00 seconds of test
execution. The custom-policy tests passed; the removal did not change the
generic policy interface. Native feature test caches were enabled; tests
still executed and verified their results.

A newly built release CLI passed all six native smoke cases on Linux
(atomics, tasks, synchronization, TCP, combined syntax SDK, and function
references). Windows x86-64 and macOS ARM64 compiler type-checks passed.
The new `tools/ci/native_smoke.py` and `.github/workflows/native-smoke.yml`
provide native validation on those operating systems. The workflow has not
been committed, pushed or executed on GitHub. Its non-Linux results are
therefore still unverified. See CONTRIBUTING.md for local usage.

Paired GC-only benchmark: `benchmarks/results/2026-11-29-gc-only-paired.json`.
Compared the immediately pre-removal release CLI with the GC-only release CLI
on Linux, Nim 2.2.10, CPU affinity [0,1,2,3], five paired repeats, with no
concurrent regression/build jobs during measurement (ordinary desktop activity
continued). All 18 workloads completed with validated checksums for both
versions; frame size probes were identical. Median wall milliseconds:

| Workload | Before | GC only |
|---|---:|---:|
| direct | 2.62 | 2.72 |
| spawn | 10.20 | 10.24 |
| yield | 25.31 | 26.16 |
| sleep | 21.71 | 20.93 |
| channel | 9.53 | 10.07 |
| cpu1 | 316.22 | 305.79 |
| cpu4 | 205.39 | 223.45 |
| mixed-tcp | 76.84 | 77.69 |
| pure1 | 51.21 | 56.14 |
| pure2 | 32.51 | 34.81 |
| pure4 | 19.82 | 17.75 |
| alloc1 | 72.26 | 69.93 |
| alloc2 | 57.85 | 67.58 |
| alloc4 | 58.73 | 55.14 |
| spawn-direct | 9.19 | 10.59 |

The short series does not establish a causal performance change from removal:
alloc2 and spawn-direct were slower by 16.8% and 15.2%, respectively; pure4
was faster by 10.4%. Native Nim pure1/pure2/pure4 references were 35.60,
19.58 and 16.20 ms; they are arithmetic references, not equivalent managed
runtimes. Earlier mixed-TCP and allocation concerns versus the older
concurrency baseline are not resolved by a comparison against the immediately
pre-removal build. No native non-Linux execution or full performance
acceptance is claimed.
