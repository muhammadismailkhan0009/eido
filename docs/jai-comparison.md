# Eido versus modern Jai — research reference

Date: 2026-12-01. Status: comparative research, not an approved implementation plan.

## Scope and evidence

Compare Eido's December 2026 working-tree design (baseline b1f3be9 plus uncommitted flow and unified I/O work) against publicly documented modern Jai, rather than treating the historical Jai Primer as a current specification. Jai's compiler is privately distributed; the exact latest beta, completeness of public documentation, and comparative runtime/compile-time performance were not independently verified. Reported beta features and commercial use are not proof of correctness or performance for Eido's workloads. The original primer is explicitly disclaimed by its author and mixes implemented and proposed ideas.

## Comparison

| Dimension | Modern Jai (public documentation) | Eido (current design/implementation) |
| --- | --- | --- |
| Goal | Low-friction, data-oriented native systems programming | Explicit enterprise and systems programming with architectural enforcement |
| Backend | Fast x64 and optimizing LLVM backends | Typed HIR to Nim/C to native |
| Compile-time execution | General execution with #run and compiler bytecode execution | Eido-written native workers with specialized SDKs; no equivalent general constant embedding facility established |
| Compiler interaction | Compiler messages, workspaces, inspection, code generation and rewriting | Grammar, Syntax, Semantic, Layout, StorageInfo and MemoryPolicy APIs; bounded recipes and typed expansion |
| Grammar | Macros, code insertion and existing grammar extension points | Opt-in library-defined operators, grammar productions, types and DSLs; broader lexical transformations pending |
| Generics | Type/value polymorphism, specialization | Generic classes/interfaces; general generic functions and value parameters remain gaps |
| Allocation | Contextual allocator and temporary allocation facilities | Unified Storage substrate and selectable Eido-defined lifecycle policies |
| Lifetime | Manual management | GC default, no automatic policy, or custom policy; explicit Storage; bundled RC removed |
| Physical layout | Metaprogramming-based data transformations | Named field-order/offset/alignment layouts, selected per concrete class at compile time |
| Collection layout | AoS/SoA achievable through metaprogramming; historical dedicated SoA syntax removed | AoS via inline Storage; transparent SoA/AoSoA not implemented |
| Reflection | Rich type information and compile-time inspection | Restricted semantic/layout introspection; no comparable general runtime reflection verified |
| Low-level control | SIMD, assembly and optimization facilities | No comparable general explicit SIMD/assembly surface established |
| Return values | Multiple | Zero or one |
| Concurrency | Threads and synchronization; comparable structured dependency-flow model not established by sources | Scoped tasks, CPU/I/O policies, dependency flow and CPS; flow-specific compiler lowering pending replacement |
| Contracts | Custom checks/metaprogramming; no comparable native contract system established | require, ensure, invariant, observational-call checks, inherited interface contracts |
| Modules | Module visibility and programmable checks | Explicit module architecture, adoption, providers and compiler-enforced boundaries |
| Build | Programmable compilation and workspaces | CLI and manifest-driven |
| Maturity | More extensive systems/game development history | Pre-alpha; no comparative production-readiness or performance claim |

## Architectural lessons

- Jai exposes general programmable compilation, not merely macro substitution: compiler messages, workspaces, inspection of checked declarations, code insertion/rewriting and custom checking. Study how Eido can expose similarly useful operations while keeping compiler-owned facts, validated handles, normal semantic revalidation, hygiene, bounded execution, source provenance and explicit worker trust. Do not equate unrestricted AST mutation with safety or assume all Jai transformations are available at every phase.
- Eido's distinct grammar extensibility allows libraries to introduce syntax and lower it into ordinary Eido. Jai's documented mechanisms operate primarily within its existing grammar; no comparable general facility was verified. The mechanisms are complementary, not mutually exclusive. Eido's flow migration is the immediate test of general checked lexical transformations; current hardcoded lowering is a temporary behavior reference.
- General compile-time computation and embedding computed data (lookup tables, specialization, compile-time tests and checks) are valuable alongside syntax expansion. Investigate phase boundaries, host/target distinction, reproducibility, capability restrictions and caching before extending the SDK.
- Jai's implicit context/allocator propagation can give a call tree a different allocator without changing every signature. Eido separates logical copy/ref semantics, lifecycle policy and physical Storage; scoped allocation could complement that architecture. Investigate escape/lifetime rules, task inheritance, cancellation, library cooperation and explicit versus implicit context before designing it. No scoped arena syntax is approved.
- Jai's data-oriented approach favors general mechanisms over specialized syntax. Eido's current layout API reorders fields within individual payloads, not across a collection. Investigate library-defined AoS/SoA/AoSoA layouts, field access/proxy semantics, vectorization, ABI, alignment, aliasing and GC tracing. Joint allocation of multiple arrays could build on raw Storage, alignment and reserveAt; the historical Jai Primer's joint allocation example was a proposal, not proof of a modern feature.
- Eido's explicit contracts, object identity, modules, and selectable memory policy remain valuable differentiators; deep copies, runtime checks and GC may cost performance. Compare equivalent work and safety guarantees rather than infer runtime superiority from design alone.
- Jai's fast development backend and LLVM optimization path motivate future compilation-performance investigation. Do not compare reported lines/second against Eido without reproducible workloads and consistent build scope.

## Research backlog (not approved implementation)

| Priority for future investigation | Topic |
| --- | --- |
| P0 | General checked compiler inspection/transformation; general compile-time execution |
| P1 | Contextual allocators; generic functions and value specialization; collection layouts; programmable compile-time checks |
| P2 | Programmable build workspaces; runtime reflection; fast native backend |
| Additional | Joint allocation, explicit optimization controls, unified local/global function syntax, data structure versioning |

Priority here expresses research relevance, not permission to change the current schedule. Preserve the approved direction: finish the flow/metaprogramming correction first, then implement and test the One Billion Row Challenge. Revisit other features on actual workload evidence and explicit approval. Concurrency optimization remains deferred. No new compiler feature or change in roadmap is authorized by this comparison.

## References

Public reading list from the comparison; mutable community references are not a pinned compiler specification.

- [Jai Community Library — Metaprogramming](https://github.com/Jai-Community/Jai-Community-Library/wiki/Metaprogramming)
- [The Way to Jai](https://github.com/Ivo-Balbaert/The_Way_to_Jai)
- [Jai manual](https://jaimanual.com/)
- [Jai compiler internals — Raphael Luba](https://www.youtube.com/watch?v=sT-RfeF3Ado)
- [Historical Jai Primer](https://github.com/BSVino/JaiPrimer/blob/master/JaiPrimer.md) (historical comparison only; author disclaimer)

Local Eido references:

- [Metaprogramming](features/metaprogramming.md)
- [Flow migration](features/flow-metaprogramming-migration.md)
- [Concurrency](features/concurrency.md)
- [Layout declarations](features/layout-declarations.md)
- [Memory strategies](features/memory-strategies.md)
- [Storage](features/storage.md)
- [Copy/ref semantics](features/class-copy-ref-semantics.md)
- [Contracts](features/contracts.md)
- [Modules](features/modules.md)

No benchmarks were run for this research note, no private Jai compiler was inspected, and no new research claims about exact beta versions or release dates are required for its architectural conclusions.
