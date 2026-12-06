# Nominal identity escape and binding liveness

The compiler provides on-demand lifetime inspection through
`tooling/compiler_service.analyzeLifetime(checked)`, using resolved specialized
HIR. It introduces no source annotations, runtime hooks, or memory policy
selection. Normal compilation and generated memory-management code are unchanged.

## Escape and provenance

The pass in `semantic/lifetime/escape_analysis.nim` tracks nominal class and
interface input positions, explicit construction/copy sites, and nominal
call-result sites. These are source/HIR sites, not dynamic allocation counts.
A call result is a returned handle, not a proof of a new allocation. An
explicit construction can also be materialized in manual Storage.

Origins propagate through local initialization, assignment, ref, optional
wrappers, interface conversions, field projections, and construction inputs.
The pass merges control-flow alternatives, including loop-carried assignments.
A copy records a separate site; class-only graphs are detached, while graphs
containing interface handles or Storage descriptors are conservatively
classified as potentially sharing reachability. Existing semantic restrictions
on copying Storage owners still apply.

Each site/input records independent may-reasons:

- returned (including reachability through a returned aggregate);
- stored (potential publication through a field write);
- opaque call (an unknown callee may retain the supplied identity).

Known field-store destinations use the same owner/behavior/member/class-owned
key as the effect pass. A destination can retain an identity indirectly
through an aggregate; it does not assert a direct pointer assignment. Known
call summaries propagate reasons and destination sets by input position until
a fixed point, including recursion. Returned-input provenance flows into the
caller rather than automatically being classified as publication there.
Native calls and dynamic dispatch remain conservative; uncertainty propagates
through the call graph. Contracts and implicit invariants are visited too.
Generated flow adapter construction captures ordinary receiver/arguments,
so scheduler publication is visible in the lowered HIR.

## Binding liveness

The existing continuation CFG/liveness pass is reused for ordinary HIR and
optionally for explicitly seeded suspension summaries. Instruction boundaries
record live-before, live-after, uses and definitions. The block terminal
boundary includes lexical-exit and terminal transfer facts; entry contract
uses are reported separately. Branches, loop backedges, break/continue,
assignment kills, return expressions and normal-exit contracts are included.
Existing continuation publication and live-across sets are preserved.
Nominal slots identify class/interface bindings, not guaranteed GC roots.

## Limits

This pass is flow-insensitive for origins, context-insensitive for call
summaries, and only declaration-sensitive for destination fields. It treats
every existing field replacement as potential publication, even on a fresh
local object. Field projections conservatively inherit receiver origins.
It does not resolve heap aliases, model native addresses, inspect static
initializer lifetimes, or prove that a returned object is unshared. Raw
Storage and String lifetime are separate concerns. Generated/backend
instrumentation is outside these reports. Empty reasons mean no escape was
observed by this model, NOT a proof of nonescape. An identity can have several
reasons, and an individual site's uncertainty must be interpreted together
with its callable's uncertainty.

A dead local binding does not imply a dead object; no root registrations
are removed and no stack placement, early frees, trace omission, or
behavior-specific collection is enabled. To turn these reports into a safe
optimization, the next work must establish stronger alias/publication
constraints and validate the memory-policy/backend boundaries, or use a
separate conservative root-liveness proof. The syntax and policy interface
remain unchanged.

## Verification

The semantic lifetime test suite includes local alias/copy, field publication,
recursive calls, interface dispatch, factory results, contracts, loops,
suspension and real lowered flow captures. The analysis was also run on the
existing Map, flow and enterprise fixtures with their embedded SDK declarations.
These counts are analysis workload statistics, not runtime benchmark results.

## Deferred root-retirement experiment

The separate opt-in root-retirement experiment is preserved on the local
`experiment/root-shortening` branch, with its implementation, tests and
original experimental results. It is not part of the production compiler
on main. The analysis described above remains available without changing
generated memory-management code.
