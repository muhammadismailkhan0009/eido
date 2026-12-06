# Advisory structured-flow safety (P5)

Run `eido check module.yaml --concurrency-safety` to request the report. The normal check/build path does not require or enforce this report. Tooling exposes `analyzeConcurrencySafety` over checked HIR. No source annotations, implicit locks, scheduler changes, or rejection of otherwise valid code are introduced.

Flow lowering preserves submission provenance, including the original resolved call, lexical task/scope IDs, actual emitted readiness edges, source span and repeated-site status. The analysis uses direct/transitive behavior field effects and compares unordered sibling submissions. Transitive readiness edges suppress ordered pairs; reassignment of deferred handles cannot establish an ordering proof. A loop submission is also compared with itself.

Storage provenance tracks descriptor arguments, fields, local aliases, views and slices through resolved calls to a fixed point. Recognized read/write/release/bit and range comparison operations are attributed to the behavior-qualified backing field. This distinguishes mutation of backing data from replacement of its descriptor.

- EIDO5100: possible read/write or write/write overlap on a nominal field or its Storage backing.
- EIDO5101: effects are not fully verified, for example native/interface dispatch or opaque Storage access.

These are warnings, not race-freedom certificates. Instance effects are declaration-level: different instances of the same class can yield false positives. Different field declarations can still refer to shared objects or backing memory. No receiver-disjointness, arbitrary pointer aliasing, range-disjointness, lockset or branch-exclusivity proof is provided. Parent/submitter interference, cross-scope tasks and manually submitted tasks are not comprehensively compared. A report without warnings is not a guarantee of safety. `uses` is an access dependency, not an independence or synchronization declaration.

Regression: `compiler/tests/semantic/analysis/concurrency_safety_test.nim`, including the actual 1BRC worker table backing accesses. The four worker tables are independently allocated by the example; the report can still flag their common field declarations.
