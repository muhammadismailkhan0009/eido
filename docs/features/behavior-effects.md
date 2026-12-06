# Inferred behavior effects

Mandatory behavior declarations express direct member-access permissions.
They do not express what a method actually does or establish object lifetime
boundaries. The compiler's field-sensitive may-effect analysis complements
these declarations without any new source annotations.

The analysis lives in `compiler/src/semantic/effects/behavior_effects.nim`.
It operates on resolved, specialized HIR and is available on demand through
`tooling/compiler_service.analyzeBehaviorEffects(checked)`. It does not change
normal compilation, contract acceptance, generated code, the selected memory
policy, or scheduling decisions.

## Facts

Every nominal field fact identifies the declaring class, declaring behavior,
member name and whether the slot is class-owned or instance-owned. Each
function/method has direct facts and a transitive summary:

- reads and writes of resolved nominal fields;
- fields initialized during nominal construction (separate from writes to
  existing objects);
- nominal types constructed or explicitly copied;
- writes/initializations of class- or interface-typed fields, which are
  potential identity stores rather than proven escapes;
- resolved callees and uncertainty markers.

Local variable mutation is not a nominal field effect. Class invariants and
explicit/inherited callable contracts contribute their reads and calls.
Resolved interface implementations contribute their known effects; interface
dispatch nevertheless retains an uncertainty marker. Native calls, deep copy,
missing declaration metadata and unresolved callees also retain uncertainty.
The reverse-call worklist computes a fixed point, including recursive calls.

## Interpretation

These are declaration-level may-sets, not points-to sets or dynamic receiver
identities. Two distinct fields may reference the same object; two accesses
to the same field declaration may target independent instances. A construction
site may be inline or managed, so construction counts are not allocation
counts. String allocation, raw Storage addresses and backend/runtime
instrumentation are outside this nominal-field summary. Native calls are
unknown even when a narrower observational contract permits them.

Do not use an empty writes set alone as proof of purity, independence,
non-retention, or absence of allocation. Escape/points-to/liveness analysis
and the treatment of non-nominal memory effects remain separate follow-up work.
No memory reclamation or concurrency optimization is enabled by this pass.

## Representative SDK organization

The refactoring preserves field declaration order, method names and interface
APIs. TCP connections separate transport/leases, endpoint data, transfer,
receiving and sending. RuntimeState separates configuration, lifecycle,
dedicated workers, queues, worker storage and scheduling. ManagedGcRuntime
separates contexts, tracing, headers, allocation, reclamation and collection.
The enterprise demo's Order separates details, workflow and reporting.
Storage retains its existing public `memory` compartment for now; finer public
API organization requires a separate design decision.

The memory policy's existing string-based callback registrations still identify
class and method names rather than source access paths. This refactoring does
not change that compile-time binding ABI.

See [nominal lifetime analysis](lifetime-analysis.md) for the separate
identity-provenance and binding-liveness inspection pass.

## Managed-policy tracing optimization

The bundled GC now projects the existing generic field metadata into a
reference-only descriptor prefix per type, so marking no longer tests scalar
field flags for every visited object. The initial reservation is still
bounded by total field count; the boolean identity table is removed. This
is an Eido runtime policy optimization, not a compiler or behavior-specific
collection algorithm. The layout and policy hook signatures are unchanged.
Full tracing still visits all reachable references regardless of behavior.
See `benchmarks/gc/README.md` for the controlled comparison.
