# Flow as an Eido syntax provider — proposed correction

**Status update (2026-12-02): DEFERRED.** See [deferred architecture and roadmap](metaprogramming-deferred.md). 1BRC is now the next milestone; existing implementation is retained. The plan below is historical, not active authorization.

2026-12-01. Design pending approval; no production implementation in this record.

## Objective

User requires structured concurrency to be implemented through ordinary Eido
APIs, with Eido-written syntax extensions translating source into those APIs.
Current flow syntax is a working but compiler-specific implementation. Keep it
as the behavior reference while developing the replacement, then remove its
special parser/semantic/lowering machinery. Do not move the same specialization
behind a native macro function. No new scheduler or concurrency optimization.

## Actual gap

The existing Grammar SDK supports statement productions, captured core blocks,
typed expression productions and declarative categories. Syntax provides builders,
hygienic fresh symbols, structured declaration recipes and limited typed helper/
adapter generation; Semantic exposes read-only checked facts about captures.
It does not expose a general checked lexical block with binding identities,
extension-region-local nested syntax, recursive traversal/rewrite, resolved
call targets and full typed generated helper bodies. The current flow_lowering
pass supplies those operations and its flow-specific transformation directly.

## Proposed architecture and work

1. Establish an ordinary Eido API equivalence fixture for the existing flow
   behavior, using explicit structured scope entry, dependency submission,
   deferred value resolution and completion. Audit FlowOps, FlowScopes,
   TaskDependencies and generated adapter contracts; expose only necessary
   safe provider-visible operations through module architecture, without
   exposing mutable scheduler internals.
2. Generalize grammar registration for lexical region-local forms and typed
   statement/block transformations. Nested providers and ordinary identifiers
   must remain unambiguous. No flow-specific parser node/flag or policy number
   in the generic extension mechanism.
3. Extend the compile-time SDK with opaque, request-scoped block/statement/
   expression/type/binding handles, traversal, resolved calls and lexical
   identities, checked hygienic builders and private declaration generation.
   Allow local type inference, explicit ref/copy, typed class/interface
   adapters and rewriting of binding uses, assignments and control flow.
   Recheck generated output against ordinary semantic rules, contracts,
   storage restrictions and suspension/ownership analysis. Never trust raw
   arbitrary HIR emitted by an extension. Preserve invocation/source
   attribution; bound expansion and validate handle use.
4. Implement dependency collection, scope nesting, demand insertion, deferred
   assignment and exit rewriting in stdlib/syntax/concurrency/Extension.eido
   (or its Eido helper sources). Lower to ordinary Eido concurrency API calls
   with typed generated task bodies. Preserve eager evaluation of ordinary
   compound arguments and current flow scheduling/failure semantics.
5. Remove hardcoded startsFlowRegion, flowDepth, flowPolicy, AST/HIR flow flags,
   flowSeeds and flow-specific lowering after parity. General semantic analysis
   and native/CPS backend remain in Nim. Keep explicit provider trust policy;
   use syntaxImports and --trust-syntax in fixtures unless separately approved
   default activation is designed. Do not silently authorize arbitrary workers.
6. Verify all existing flow and unified I/O cases, including nested regions,
   one worker, optional/interface/method/function-ref results, dependencies,
   mutation, early return, loop exits, cancellation, private fault cleanup,
   raw Storage restrictions and no premature buffer/handle release. Verify
   extension disabled and ordinary cpu/io/flow names remain usable. Add a
   second independent non-concurrency typed block transformation to show the
   mechanism is general. Run full regression; record native portability and
   tooling limits. No commit without explicit approval.

Exact SDK signatures, expansion staging and runtime API exposure must be
settled before production implementation. An untyped textual macro alone
cannot be assumed to preserve checked lexical bindings or exit semantics.
Do not claim unrestricted compiler plugins or general language semantics.

## Next milestone after correction: 1BRC

User explicitly prioritized the One Billion Row Challenge implementation and
testing immediately after the flow/metaprogramming correction, ahead of generic
collections/text/serialization roadmaps. Implement a correct sequential baseline
and concurrent partitioned version in Eido using the existing filesystem,
Storage, structured concurrency and new syntax provider. Add the minimum
collection/hash-table and byte-oriented text facilities demonstrated necessary
by this real workload. Read bounded chunks or positional ranges, handle row
boundaries, use worker-local aggregation (integer tenths, min/max/sum/count),
merge correctly, and compare output with an independent reference. Start with
small deterministic edge fixtures, scale to generated billion-row input subject
to available disk/time, document data generation, correctness and measured
conditions. No claim of completed full-scale benchmark until actually run.
Do not silently enable mmap, SIMD, deferred concurrency optimization, or
platform-specific fast paths. Revisit only when measurements justify them.
