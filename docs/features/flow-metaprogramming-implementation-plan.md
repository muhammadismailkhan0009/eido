# General typed regions and flow migration — implementation plan

**Status update (2026-12-02): DEFERRED.** See [deferred architecture and roadmap](metaprogramming-deferred.md). 1BRC is now the next milestone; existing implementation is retained. The plan below is historical, not active authorization.

Date: 2026-12-01. Approved by user. Implementation partially complete; migration gate NOT passed.
Supersedes the initial migration outline for implementation details.
Preserve existing uncommitted concurrency and unified I/O work. No commit.

## 1. Architecture and baseline

The syntax provider (stdlib/syntax/concurrency) owns the meaning and spelling
of flow, cpu, io, blocking, dedicated, dependency discovery, eager evaluation,
deferred binding rewrites, policy choice, and lexical exit cleanup. Compiler
owns parsing extensions, ordinary lexical/type/effect analysis, generic
specialization, validated hygienic recipes, code generation and existing native
execution infrastructure. No flow-specific native macro, AST flag, synthetic
semantic node or hidden lowering dispatch. The existing hardcoded flow is a
temporary differential oracle, not the desired implementation.

First build syntax-free native fixtures through ordinary Eido source:
scope open/inherited/requireFinish, independent/dependent submissions,
completion with optional payload, ready vs demand, nested one-worker flow
equivalent, failure cleanup and raw Storage restrictions. Audit FlowScopes,
FlowOps<T>, FlowValue<T>, TaskDependencies and Tasks.startAfter. Current
TaskDependencies is a concrete mutable class with private linked-list state;
do not simply export it in violation of module architecture or expose scheduler
state. Use an opaque dependency-builder interface/factory or equivalent safe
facade, snapshot and validate dependency IDs on submission, preserve scope
owner checks and immutable captures. Export only the necessary static operations
and opaque capabilities; use ordinary transitive API types for payloads and
results. Do not duplicate scheduler logic or change task semantics. Existing
Scopes<T>.run remains a supported structured callback API. Flow uses explicit
lexical open/finish because enclosing-function return/break/continue and local
mutation cannot generally be modeled as a naive callback without control
transfer conversion. Test syntax-free usage under the same runtime policies.
Resolve any private native value-forwarding helpers through ordinary checked
library APIs; preserve present optional-none distinct from missing task outcome.
Keep raw Storage boundary restriction enforced for the generated task adapter
and the ordinary submission contract where feasible; do not broaden guarantees
to arbitrary unsafe raw aliases.

## 2. General grammar extensions and typed regions

Extend the existing Grammar/worker protocol rather than replace it.
Proposed additive SDK signatures (opaque request/registration handles are Int,
consistent with existing SDK; exact spellings may be adjusted with tests):

  Grammar.regionBlock(String captureName, String regionName) returns Int
  Grammar.typedStatementProduction(String identity, Int pattern)
  Grammar.regionExpression(String regionName, String identity,
                           Int pattern, String projectedCapture)
  Grammar.regionStatement(String regionName, String identity,
                          Int pattern, String projectedCapture)
  Grammar.statement(String captureName) returns Int

The last two define nested forms visible only in the registered lexical region.
Each has a checked ordinary expression/statement projection (initially a named
capture, not arbitrary type rules). Preserve a generic qualified annotation
on the projected node, with all captured syntax and source ranges, until the
enclosing typed region is transformed. For flow register a runtime-optional
header plus regionBlock; register contextual expression markers over calls
and statement markers over call statements. Parser uses registered qualified
region identity and form, not a policy number. Provider validates allowed
positions and call shape. A marker must be consumed by its owning region;
no silent fallback if left over. Ordinary names and unambiguous calls such as
cpu(...) and flow(...) retain their meaning. Ambiguity diagnosed, no import
order precedence. Nested ordinary control flow inherits the lexical region
context; nested same-provider regions are transformed with enclosing binding
state, not prematurely in isolation. Different providers have explicit
composition order; reject overlapping or cyclic transformations rather than
promise unrestricted composition. Existing statement/expression/type/declaration
providers unchanged. Keep provider manifest syntaxImports and explicit
--trust-syntax; migrate consumers and CI fixtures, no implicit trust changes.

## 3. Typed inspection and validated rewriting

Provide a read-only checked snapshot, not mutable raw Nim HIR or compiler IDs.
Handle kinds and identity are scoped to one expansion request and validated
on every use. Reuse existing Grammar, Semantic, Syntax, MacroHost where
appropriate, add dedicated Tree/Rewrite classes only if helpful. Proposed
logical API shapes:

  Semantic.blockOf(Int capture) returns Int
  Semantic.statementCount(Int block) returns Int
  Semantic.statementAt(Int block, Int index) returns Int
  Semantic.kind(Int node) returns String
  Semantic.childCount(Int node) returns Int
  Semantic.childAt(Int node, Int index) returns Int
  Semantic.childRole(Int node, Int index) returns String
  Semantic.binding(Int declarationOrUse) returns Int
  Semantic.typeOf(Int expression) returns Int
  Semantic.declaredType(Int binding) returns Int
  Semantic.annotationCount(Int node) returns Int
  Semantic.annotationAt(Int node, Int index) returns Int
  Semantic.annotationRule(Int annotation) returns String
  Semantic.annotationCapture(Int annotation, String name, Int index) returns Int
  Semantic.callTarget(Int call) returns Int
  Semantic.receiver(Int call) returns Int
  Semantic.argument(Int call, Int index) returns Int (extend existing safely)
  Semantic.exitTarget(Int returnBreakContinue) returns Int

Type handles represent existing types, including primitives, generics,
interfaces, optional and function signatures; no new semantic type kinds.
Binding identities distinguish shadowing, optional proofs, receiver/parameters
and locals, not just spelling. Call descriptors include resolved receiver/
argument types, explicit conversions, callable reference and evaluation order.
Generic traversal covers statements, nested blocks, conditions, loop headers,
field access, construction, optional projections, class/interface conversions,
functions and calls. Source spans and original control targets preserved.
Zero or explicit absent-kind handle for unavailable children, no arbitrary
identifier capture, compiler memory pointer or mutable HIR.

Builders accept checked symbolic references, not strings of unchecked code:
  Syntax.reuse(Int node) returns Int
  Syntax.withChild(Int node, Int index, Int replacement) returns Int
  Syntax.bindingReference(Int binding) returns Int
  Syntax.typeOfBinding(Int binding) returns Int (or Semantic.declaredType)
  Syntax.typedVariable(Int freshSymbol, Int type, Int initializer) returns Int
  Syntax.resolvedCall(Int callable) returns Int
  Syntax.withReceiver(Int call, Int receiver) returns Int
  Syntax.nominalType(String qualifiedVisibleName) returns Int
  Syntax.construct(Int type) returns Int
  Syntax.withFieldValue(Int construction, Int field, Int value) returns Int
  Syntax.fieldAccess(Int receiver, Int field) returns Int
  Syntax.classRelation(String operation, Int value) returns Int
  Syntax.lexicalBlock(Int block) returns Int
  Syntax.breakTo(Int target) returns Int
  Syntax.continueTo(Int target) returns Int

Build on existing freshSymbol/reference/variable/assignment/block/if/loop/
return/typeArgument/argument builders. Explicit field and callable lookup
against visible nominal types, type/field handles and provider definition-site
binding are necessary for generated generic calls. Preserve copy/ref and
evaluation order. Existing captures can be reused only in valid lexical
contexts. Generic body-preserving rewrite may reuse checked structural facts,
but must materialize into ordinary analyzable AST/validated typed recipes, not
skip type checking by trusting the source HIR type field. Revalidate optional
narrowing, definite assignment, lexical targets, return coverage, contracts,
visibility, memory semantics, effects and suspension. Reject moved bound uses
outside their scope. No unrestricted mutation of original declarations.

## 4. Private typed declarations and staging

Extend existing privateFunction/privateAdapter facilities to support typed
statement bodies, typed capture fields, method parameters/results and generic
interface specialization, instead of only scalar expressions.
Proposed builder family:
  Syntax.privateClass(Int freshSymbol) returns Int
  Syntax.withTypedField(Int declaration, Int freshSymbol, Int type) returns Int
  Syntax.withTypedMethod(Int declaration, Int methodRecipe) returns Int
  Syntax.withInterface(Int declaration, Int type) returns Int
  Syntax.privateDeclaration(Int declaration) returns Int
  MacroHost.finishRegionExpansion(Int replacementBlock)

Use validated ordinary private declaration recipes for generated TaskBody
implementations; builder returns declaration/type/member handles usable in the
same expansion. No arbitrary public export or adoption injection. Validate
captures and interface signatures, use fresh identities, ensure each captured
ordinary expression evaluates once and in source order. No hidden call to
flow_lowering. Support generation of necessary generic specializations via a
bounded generic specialization queue/fixed point, not flowSeeds. Existing
specialization and semantic pipeline currently performs two passes for flow;
replace with general discovery, canonical specialization keys, dedup and
deterministic replay. Limit iterations, generated nodes/declarations and
recursive expansion; diagnose cycles. Re-key recipes to complete exposed
semantic facts, scope identities and generic specialization, never cache
live request handles. Prefer one request per outermost region, not IPC for
every AST node. Maintain source/expansion provenance and worker error
attribution. Existing native worker trust is not a security sandbox.

Staging: (a) parse/register generic projections and annotations; (b) qualify
and specialize ordinary source, analyze projected region with normal lexical
environment and original function return/loop target context; (c) give
immutable typed snapshot to provider; (d) validate and materialize replacement
and generated declarations, specialize demanded generic types, then reanalyze
affected body/whole program as needed; (e) ordinary contract/effect/
CPS/GC/backend pipeline. Never run provisional projected code. No provider
annotations survive final lowering. For nested same-provider region, one
outer request contains nested annotated regions so the provider can carry
deferred bindings and lexical scopes into inner regions. An ordinary
projection is not a new type system: initial typed regions may only express
meaning whose provisional code is analyzable under ordinary Eido rules.
Address analysis of early returns without inventing domain-specific return
rules (generic lexical region has block exit semantics). If full body
reanalysis proves necessary, choose correctness over incremental optimization.

## 5. Eido concurrency provider

Implement in stdlib/syntax/concurrency/Extension.eido and ordinary Eido helper
sources. Extend the worker manifest/source handling only if needed for helper
source composition. Retain existing spawn functionality.

Algorithm walks the typed lexical tree, maps original binding identity to
typed deferred task handle, carries lexical scope stack and loop targets:
- Open explicit/inherited scope using library API, generate hygienic local.
- For marked call, resolve receiver/arguments. Direct deferred values and the
  currently supported safe projections contribute deduplicated readiness edges.
  Ordinary compound/nested arguments evaluate eagerly in submitter; do not
  add implicit parallelism. Generate checked adapter captures and ordinary
  call with readyValue for dependencies, then FlowOps.complete (void uses a
  Boolean token); submit with ExecutionPolicy.* constants from provider.
- Plain uses demand only where needed. Reassignment replaces the deferred
  handle with immediate completed value; previously submitted captures retain
  old handle. Preserve interface dispatch, optional none, and copy/ref.
- On normal scope end drain; on return evaluate result before draining exited
  scopes; break/continue drain exactly exited scopes. Nested regions inherit
  runtime and binding information; preserve ordinary scope visibility.
- Failures/cancellation retain existing structured drain and resource cleanup
  via library APIs, not generated duplicated scheduler logic. Validate one
  compute worker and nested I/O. Raw Storage capture/return remains rejected;
  opaque group-owned resources can cross according to existing rules.

Replace the hardcoded parser and AST/HIR flow flags, specialization handling,
conditional semantic special cases, flowSeeds/lowerFlows and flow_lowering.nim
only after differential parity. Audit compiler grep for domain-specific
spellings and implementation references; no syntax-specific logic remains.
There is currently also EidoFlowFault/FlowScopes-specific native emission.
Retain existing private execution-failure protocol (it is needed by the
ordinary API too) but make emission depend on reachable runtime failure
capability, not source syntax/provider presence or FlowScopes class name.
Name it as a generic internal execution fault if safe; do not introduce a
public exception/effect system. Keep ordinary scheduler/native CPS support.

## 6. Generality and acceptance

Implement an independent Eido typed region, e.g. audit(block) or trace(block),
with provider-local annotated expression form and an ordinary Eido API to
record selected typed values, hygienic temporaries and exit instrumentation.
It must exercise recursive traversal, binding identities, generated typed
helpers and return/loop exits; a trivial string substitution is insufficient.
Use separate external provider/fixtures, no compiler branches named for it.
Test same-spelled nested bindings, mutation, capture isolation, generic/method
body specializations, correct nonlocal exits, provider composition and negative
invalid recipes/handles. No general unrestricted algebraic effects, type rules,
static lifetime system or arbitrary compiler plugins claimed.

Implementation sequence (one approved campaign):
A ordinary syntax-free reference and checked API facade;
B lexical grammar + generic projection/typed-region stage;
C typed inspection, rewrite, hygienic generated declarations, specialization;
D Eido provider implementation and differential tests against old flow;
E remove old implementation, migrate manifests/trust/CI/tooling and test
  independent provider; F full regression and benchmark parity. Preserve all
  existing uncommitted work; no commit.

Acceptance: identical existing observable flow behavior for direct/compound
dependencies, one-worker nested flow, optional/interface/method/function-ref,
mutable locals, loop/return exits, failure/cancellation, missing pools,
dedicated/blocking and resource cleanup. Explicit tests for raw Storage and
capture alias restrictions, disabled/untrusted providers, ordinary identifier
usage, reordering and single evaluation. Full current suite plus new tests,
targeted compiler/LSP checks, existing flow and unified I/O integration.
Keep compile-time performance characterization and compare representative
runtime benchmarks; no new concurrency optimization campaign. Update generated
API docs, metaprogramming docs, examples, benchmarks and native smoke.
Windows/macOS actual verification only if available, don't claim type checks
are execution. No new syntax-specific core implementation permitted.
If an expressibility/validation gap is discovered, implement generic capability
or report blocker, not another hidden domain-specific lowering shortcut.

Next milestone remains 1BRC as recorded in flow-metaprogramming-migration.md.

## Implementation checkpoint — 2026-12-01

Completed the syntax-free ordinary concurrency API gate: FlowScopes and
FlowOps are visible through the SDK; TaskDependencies is now a closed
interface, created by TaskDependencySets, with an immutable ID cursor and
private backing state. Existing publication validates visible task IDs and
snapshots dependency records. Callers must serialize builder mutation.
FlowScopes.open/requireOpen and requireFinish are paired lexical operations;
FlowOps.readyValue is a non-suspending adapter operation only for a dependency
known to be ready (not a general replacement for demand). These low-level
primitives are not a static proof of arbitrary caller resource/Storage safety.
Existing compiler lowering uses the same opaque builder while retained as
the oracle. Interface traversal adds possible overhead, not benchmarked.

Added genuine general lexical grammar: Grammar.regionBlock, regionProduction,
typedRegionProduction and regionStatementProduction. Scoped rules use ordinary
expansion callbacks; parser tracks provider-qualified active regions and
restores on block exit/speculative failure. Unknown region names rejected.
They are NOT yet the retained marker/projection protocol proposed in section 2.

Added bounded typedBlockProduction(identity, pattern, bodyCapture). One
ordinary block is provisionally analyzed in its lexical context. Recursive
read-only Semantic.regionRoot/regionKind/regionRole/regionType/regionCallable/
regionBinding/regionChildCount/regionChildAt facts expose checked HIR structure
through request-scoped handles (no raw HIR objects). Binding tokens are
equality-only. Captures undergo existing directory-use authorization before
worker observation. The provider can splice its entire original block and
build a conditional wrapper with existing hygienic recipe builders; generated
statement is reanalyzed in original scope, with return-last check. No fresh
nominal/call references, new loop barriers, nested typed block invocation or
arbitrary AST subtree relocation in this slice. No general binder-aware
rewriting, header captures, retained markers, exit target handles or typed
private declaration/specialization queue yet. Current worker tree facts
therefore cannot express full flow lowering. Keep existing working hardcoded
flow; do not mark milestone complete or advance 1BRC until migration.

Verified: explicit ordinary Eido flow fixture (no syntax provider), one
compute worker, dependent work, optional-none, nested scopes and failure;
existing flow and root failure fixtures; new independent lexical/typed block
native fixture and negatives (7 tests), existing library syntax (8), module
loader (5), manifest (7), compiler architecture (12). New suite registered in
parallel test runner. Full regression and runtime/compile-time performance
parity not run. No commit.
