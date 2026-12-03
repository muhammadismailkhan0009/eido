# Deferred metaprogramming and grammar infrastructure

Decision: 2026-12-02. User explicitly deferred unfinished metaprogramming to
prioritize settling the basic language through real application workloads.
This record supersedes the earlier requirement to migrate flow before 1BRC.
It does not authorize implementation of the deferred proposals.

## Preserve the working baseline

Keep existing grammar registration, operator precedence, untyped/typed syntax
extensions, scoped lambda subset, named function references, lexical regions,
bounded typed-block facts, ordinary concurrency facade and explicit trust.
Keep the working compiler-specific flow syntax/lowering as a temporary
implementation. Do not remove it or regress existing functionality. Existing
uncommitted code remains intact. The latest partial correction had 44 passing
targeted tests; a clean full regression after that checkpoint is outstanding.
See metaprogramming.md and flow-metaprogramming-implementation-plan.md for
implementation details and outstanding limitations.

## Recommended future architecture

User approved the layered design and zero new reserved keywords or fundamental
runtime features for metaprogramming. Defer its implementation:
- Minimal generic compiler boundary: register declarative grammar, recognize
  captures, supply structured syntax and authoritative semantic snapshots,
  execute trusted providers, validate and integrate expanded ordinary Eido.
- Prefer batched structured exchange over per-node native builder/query calls.
  Eido owns grammar descriptors, code objects, construction, traversal,
  pattern matching, substitution, quotation/splicing, rendering, expansion
  composition and application-specific transformations.
- Bootstrap from ordinary Eido APIs (pattern/quotation descriptors or parsed
  templates); build contextual pattern { ... } and quote { ... } syntax using
  the foundation. Build optional ergonomic syntax ... => forms on top of it,
  not a second compiler subsystem. Keep full programmatic SDK available.
  Exact notation, protocol and ABI are not finalized.
- Support expressions/statements/types/declarations, list and block splicing,
  recursive categories, repetition/alternatives/optionality, precedence,
  lexical regions, generic annotations with checked ordinary projections,
  lexical binders and expected types, nested expansions and callback scopes.
- Semantic facts: stable request-scoped node and binding identities, resolved
  calls and dispatch, types including optionality and generic arguments,
  declarations and field/interface signatures, scope/visibility, source spans,
  expected types, control-flow targets, relevant effects. Later memory-layout
  reflection where justified. Do not replicate type inference in Eido.
- Preserve hygiene across captured, generated and provider-bound references;
  provenance/diagnostics and ordinary access, ownership, contract and effect
  validation. Source rendering alone is insufficient to preserve bindings.
- General staged declaration integration and specialization/reanalysis with
  dependency ordering, cycle detection, resource limits and deterministic
  caching. Providers may use earlier trusted providers in a DAG. No claim
  of secure sandboxing; explicit authorization remains required.
- Move flow-specific dependency discovery, task adapter generation, demand
  insertion, assignments, nested scopes and exit rewriting to Eido when
  generic infrastructure is complete. Remove old lowering only after parity.
  Retain ordinary runtime/structured concurrency APIs. Decouple private flow
  fault emission from syntax-specific detection without new exception semantics.

## Grammar-driven infrastructure / Tree-sitter investigation (deferred)

Goal: a single authoritative ordinary Eido grammar, rather than Tree-sitter
for dynamically registered user grammar. Evaluate replacing the handwritten
ordinary parser with a generated Tree-sitter C parser, retaining the generic
extension recognizer. Use grammar.json and node-types.json to generate Eido
syntax data models, builders, traversal and structural validation. Generate
renderers with supplementary precedence/parenthesis, token, escaping and
formatting rules; reuse metadata for documentation and editor tooling.
Tree-sitter does not itself construct arbitrary new trees or generate source,
resolve semantic bindings or perform typed expansion.

Prototype only when resumed. Compare Tree-sitter against BNFC (generated AST
and pretty-printer) and a shared grammar specification targeting the current
parser. Resolve ordinary-fragment boundaries and nested custom syntax without
hardcoding individual extensions. Avoid permanent independent ordinary grammars.
Require full syntax/diagnostic and extension parity, round trips, unchanged
backend/HIR behavior, portability (no distributed JS/CLI dependency), measured
cold compile time and memory, incremental editor metrics and no material
performance regression. Runtime output equivalence should preserve application
performance; compile-time performance neutrality is unverified. No parser
replacement or dependency adoption approved now.

## Future acceptance

Independent examples: simple repeat, typed and inferred noncapturing lambda,
interface-backed explicit copy/ref closures, first-order kappa-inspired
abstraction, callback-scoped transactions, recursive logic grammar, derived
serialization, pattern matching, and full structured flow. Separate runtime
requirements (e.g. transactions, capturing structural function ABI, algebraic
effects) from metaprogram expressibility; do not imply those are implemented.
Test self-bootstrapping ergonomic syntax with ordinary SDK, multiple providers,
hygiene, binding resolution, control-flow exits, specialization, trust denial,
invalid expansion rejection, and full regression. Prior native-builder plan is
a historical implementation reference, not the next active milestone.

## Active roadmap

1. One Billion Row Challenge (1BRC) now, using existing ordinary Eido and
   current concurrency implementation. Workload-driven collections and text
   improvements only where required. Correct sequential baseline, partitioned
   concurrent version, independent reference and deterministic edge fixtures;
   scale and benchmark with actual input and environment recorded.
2. Continue basics/ecosystem development driven by real applications:
   collections/text as needed, serialization, HTTP/HTTPS/TLS, database/framework
   infrastructure. Exact subsequent scope to be confirmed after 1BRC.
3. Revisit deferred metaprogramming and grammar work once basics are settled,
   with priority explicitly reassessed by user.

No performance optimization campaign, new parser dependency, code deletion,
commit or push is authorized by this deferral. Concurrency performance audit
remains deferred until actual bottlenecks justify revisiting it.
