# Metaprogramming and language extensibility

**2026-12-02 priority update:** Unfinished work is deferred; implemented functionality remains supported. See [deferred metaprogramming and grammar recommendations](metaprogramming-deferred.md).

Status: research and architectural direction approved 2026-11-29. Bounded v0 implementation; see the chronological implementation ledger and closure scope below. SDK signatures and individual standard-library notation remain experimental, not frozen public compatibility contracts. Concurrency baseline: 5f65406. Do not commit implementation without explicit approval.

## Objective

Allow independently authored Eido libraries to define grammatical forms and lower them to ordinary, validated Eido. Keep existing core semantics stable. Primary motivating use: parallelize unchanged application functions through library-defined syntax over the existing concurrency engine. Other acceptance examples: pipeline operators, quotations, declaration generators, lambdas, comprehensions, pattern matching, parallel loops, grammar DSL and embedded SQL-like DSL. No extension-specific compiler branches.

## Architecture

1. Discover manifest/module dependency graph and explicitly activated syntax exports before parsing consumer source. Separate syntax activation from ordinary imports and runtime dependencies. No implicit downstream activation.
2. Preserve core recursive-descent grammar; use extensible precedence-aware expression parsing (Pratt-style) and a declarative rule engine. Add contextual word/operator matching over a stable lexical foundation, preserving core tokens, nested generic closing delimiters and old source meaning.
3. Support expression, statement, declaration and type categories, parameter/pattern forms where supported, and namespaced user-defined categories. Rules include literal, category reference, sequence, alternatives, optional, repetition, separator, named capture and bounded lookahead. Support prefix/infix/postfix and multi-token forms, including shared prefix cases such as grouped expressions versus lambdas. Reject nullable repetition, unsupported recursive cycles, ambiguous competing parses and exhausted exploration budgets with diagnostics. General left recursion beyond controlled expression parsing is deferred.
4. Compose operator precedences with relative constraints against stable core precedence; reject cycles, inconsistent associativity and incomparable mixed operators unless parentheses disambiguate. Do not silently break ties by import order or arbitrary topological sorting. Validate composition at registration and parsing; no claim of complete static ambiguity detection.
5. Preserve structured extension nodes, source spans and expansion provenance. Perform untyped expansion, declaration generation and demand-driven typed expansion with controlled declaration registration. Resolve types in the appropriate lexical environment and specialization context. Detect expansion/elaboration cycles; do not implement an unbounded whole-program reanalysis loop. Validate all generated core declarations and expressions normally. Keep expansion-specific representations out of final core HIR and target backend, except independently supported core callable semantics.
6. Reuse the same expanded result or deterministically reconstruct it across analysis, runtime-source selection and compiler tooling; do not run non-idempotent expansion twice accidentally.

## Public compile-time SDK

Use ordinary Eido APIs with compiler-owned opaque, validated, session-scoped handles, not Nim AST layouts or raw compiler pointers. Version the SDK and protocol. Proposed responsibilities:
- Grammar: construct and register declarative rules, categories, precedence, associativity and transformer identity.
- Syntax: inspect immutable token/structured nodes, captures, child lists, source locations; construct expressions/statements/types/declarations and splice existing nodes while preserving origin.
- Semantic: query types, callable signatures, binding identities, visible declarations, free variables, fields, interfaces and contracts as available at the current phase. Reuse or unify existing memory-policy reflection where practical without breaking its ABI. Layout and suspension information must not be reported as final before the corresponding analysis runs.
- Expansion: construct fresh binding identities, use explicit definition-site or use-site references, emit private helper declarations, report diagnostics, replace input nodes. Public declarations generated only at the appropriate declaration phase. Reject invalid handles, phase-inappropriate operations and visibility bypasses.
- Compiler: context and capability discovery; no arbitrary mutation of compiler internals.

Hygiene must preserve binding identity rather than merely use unlikely spellings. Original spliced syntax retains use-site resolution; introduced locals receive fresh identities and library references resolve at definition site subject to visibility. Deliberate capture must be explicit. Quotation and grammar-definition sugar should bootstrap as libraries over primitive builders. Ordinary source strings are not the authoritative representation.

## First-class function references (core)

Investigated Option A is now part of the approved architectural direction. Reuse existing keywords, provisionally:
```eido
function multiply(Int a, Int b) returns Int {
    return a * b;
}
var operation = multiply;
var result = operation(10, 20);
```
Proposed signature type: `function(Int, Int) returns Int`. Support statically checked arbitrary arity, void/nonvoid results, storing, passing, returning and invoking named functions. Decide concrete syntax for nested/optional callable types, class-owned static methods and resolution/shadowing before locking grammar. Plain references are copyable non-managed values with no mandatory managed allocation; optimize known targets to direct calls. No arbitrary integer-to-callable conversion. Distinguish callable references from capturing objects. Generic method/function inference, variadic submission, bound receivers and escaping mutable local captures are not implied by this proposal.

The compiler must preserve contracts, ABI, reachability and memory instrumentation across indirect calls; extend call graph, suspension inference and CPS to conservative possible-target sets. Unknown or potentially suspending targets cannot be silently treated as non-suspending or accepted in incompatible execution policies. Native representation, Storage/optional integration and target-table/direct-dispatch tradeoffs need design and verification. Function references alone do not provide arbitrary typed argument binding through existing class-only generics.

## Execution host and trust

Generalize existing compile-time host toward persistent native build-machine workers and a versioned bidirectional protocol. Keep parser/symbol tables owned by compiler; worker handles are checked for kind, phase, session and visibility. Keep protocol messages separate from diagnostics. Use bounded lengths, timeouts, cancellation, crash cleanup and expansion/resource budgets. Cache compiled workers using content and compiler/SDK/toolchain/host identities; grammar cache by activation set; expansion cache only with correct semantic dependency tracking (conservative whole-project invalidation is acceptable initially). No hidden cross-build worker state. Do not assume persistent native subprocesses are sandboxed: explicitly trust authorized code, including transitive compile-time dependencies, before executing, especially in LSP. Untrusted extensions do not execute automatically. Restrict available SDK operations but do not promise OS-level security from API restrictions alone. WASM or another enforced sandbox remains future investigation. No mandatory target runtime dependency; macro execution occurs on build machine, independent of target.

## Standard-library validation

Implement test libraries without specialized compiler support. Pipeline and hygienic statement generation prove generic parsing/expansion; quotation and grammar DSL prove self-applicability; declaration generators prove phase-aware inspection/registration; lambdas prove typed captures and generated callable objects; spawn and parallel loops prove integration with Tasks<T>.cpu/io/blocking/dedicated and CPS. Spawn default proposal evaluates arguments once in ordinary caller order before submitting captured inputs; explicit copy/ref and resource lifetime constraints remain intact. No silent mutable stack captures. Runtime selection and execution policies must be explicit in library design. Pattern matching, comprehensions and embedded DSLs must lower to expressible core constructs; hardware syntax is not FPGA synthesis support.

## Tooling and Tree-sitter

Authoritative parser remains Eido's extensible frontend. Tree-sitter is a reference for grammar DSLs, contextual lexing, incremental trees, error recovery and diagnostics; optional future tooling integration or generation of editor grammars from the same registered grammar data. No mandatory Tree-sitter dependency, second authoritative grammar, or parser-generation pipeline in this campaign. Existing editor/LSP services must handle extension activation, trust, source mappings, diagnostics, completion, navigation and formatting incrementally.

## Implementation sequence and acceptance

Integrated campaign, incremental verification: host/protocol/trust, grammar/parser, structured Syntax SDK/hygiene, typed expansion and Semantic SDK, core function references and CPS, then library acceptance cases. Resolve necessary dependencies as implementation dictates; no separate feature-specific compiler hacks. Record any deviations.

Acceptance: old core programs and parser semantics preserved; deterministic activation/precedence and conflict diagnostics; hygiene across modules and nested expansion; malformed nodes and invalid generated core rejected; once-only evaluation and explicit capture/ownership; generated contracts and memory/CPS behavior equivalent to handwritten code; callable reachability and indirect suspension under supported GC/RC policies; no mandatory macro target runtime; worker crash/timeout/untrusted dependency handling; cache invalidation; IDE diagnostics and formatting; compilation overhead and equivalent-work runtime benchmark evidence. Full regression and portable target checks remain necessary; do not claim platform support from design alone. Prior concurrency TCP/allocation performance debt remains documented separately.

## Research references

- SugarJ, library-based syntactic extensibility (OOPSLA 2011): https://www.cs.cmu.edu/~ckaestne/pdf/oopsla_sugarj.pdf
- Lean 4 notation/macros/elaboration: https://lean-lang.org/doc/reference/latest/Notations-and-Macros/
- Rhombus guide and conventional-syntax macros: https://docs.racket-lang.org/rhombus-guide/
- SoundX, type-dependent desugaring: https://www.pl.informatik.uni-mainz.de/files/2019/04/soundx-popl16.pdf
- AbleC/Silver extensible language research: https://mmel.cs.umn.edu/extensibleLanguages.html
- Rust function item/pointer distinctions: https://doc.rust-lang.org/reference/types/function-item.html
- Tree-sitter grammar DSL: https://tree-sitter.github.io/tree-sitter/creating-parsers/2-the-grammar-dsl.html

## Implementation ledger: working operator extension slice

Implemented a registry-aware precedence engine replacing the old fixed expression
precedence functions. Core lexer behavior remains default; activated operators
can use extra punctuation matched over contiguous stable tokens. Registries are
sealed after bounded relative-precedence validation, namespaced by provider,
reject duplicate rules/cycles/incomparable operator combinations, and are scoped
to individual consumer modules. Existing core grouping, unary and copy/ref
behavior is retained. Symbolic prefix/infix/postfix and contextual infix words
are supported; arbitrary multi-token forms and grammar categories are not yet
implemented. Core-only operator spellings remain reserved in this slice.

Manifest prototype:
```yaml
# Consumer module.yaml
syntaxImports:
  - pipeline
# Provider module.yaml
syntaxSources:
  - Extension.eido
```

A provider is an ordinary private Eido build-machine executable using
`compiler/compile_time/api/syntax/{MacroHost,Grammar,Syntax}.eido`.
It loops on MacroHost.next(), declares precedence/operators during registration,
and returns a structured expression recipe during expansion. Provider source
files are excluded from target compilation. The first SDK uses request-local
integer handles; builders support integer literals, core unary/binary expressions,
and calls using captured identifiers and argument handles. Recipes are checked
for valid backwards references and materialized into independent core AST trees,
then undergo the normal compiler validation. No arbitrary introduced identifiers,
generated declarations, semantic type queries, or full hygiene implementation yet.
Expansion currently happens at operator parse time; subsequent general grammar
and typed expansion need a committed parse tree and explicit expansion phases.

Executable caching reuses the existing compile-time compiler host, adding
compiler/toolchain file identity to worker cache namespaces. Workers live for
one check/build; versioned bounded JSON requests and responses use atomically
published mailbox files and polling (portable first transport, not a claim of
optimal compilation performance). Requests time out after 10 seconds; worker
cleanup closes the process and mailbox. Within a compilation, recipes are cached
by rule, exposed operand facts and invocation span, not mutable ASTs, across
runtime-source reanalysis. No cross-build expansion caching or sandboxing.
Build/check/run require explicit per-provider CLI authorization:
```sh
eido build tests/integration/syntax_extensions/module.yaml \
  --trust-syntax=syntax_example.pipeline \
  --trust-syntax=syntax_example.arithmetic
```
Trust flags permit native execution with compiler-user privileges. Ordinary IDE
checks do not automatically execute declared extensions. LSP/formatter syntax
awareness and compile-time dependency graphs remain outstanding.

Verification: the new six operator parser tests and five library-defined syntax
integration tests pass on Linux. Actual Eido worker libraries compose pipeline,
custom infix and postfix operators and produce 89 in a compiled application.
Untrusted activation, duplicate operators, missing callable and invalid worker
result are rejected. The LSP binary builds. Broad frontend/project/architecture
aggregate initially reported 155 passing cases and five failing pre-existing
architecture/manifest assertions (committed CPS raw allocation calls, policy
comment vocabulary, missing procedure documentation, and stale pre-concurrency
SDK manifest expectations). These assertions were not weakened or changed to hide
the failures. Full regression, portable execution, performance measurement,
general grammar rules, full Syntax/Semantic SDK, binding hygiene, declaration
and typed expansion, function references/CPS and the remaining standard syntax
libraries are not complete.

## Implementation ledger: general grammar and staged expansion

This supersedes the operator-only parsing and expansion limitations in the
previous ledger entry. The Grammar SDK now supports literal, named expression,
identifier and braced-block captures, sequence, choice, optional, repeat,
separated and positive lookahead patterns. Eido providers register named
categories and expression/statement productions using structured rule handles.
A category or precedence group can be referenced by its qualified provider
identity when that provider is explicitly activated in the same consumer.
Declarations of categories/groups remain provider-local. Unknown categories,
cycles, nullable repetition, missing anchors and competing matches are rejected.
The current matcher is conservative and locally deterministic (greedy repetition,
no general backtracking across completed choices, no recursive custom category
graphs, literal-anchored top-level productions). It is not a generalized parser.

The parser builds explicit ekExtension/skExtension AST nodes and performs no
transformation during speculative recognition. All source units in the project
must parse and satisfy file structure before untyped expansion starts.
Expansion traverses operands and blocks bottom-up, then lowers each committed
invocation. Core semantic entry points fail closed if pending nodes leak past
expansion. Shared speculation budgets count pattern and token work; depth and
recipe-size limits bound further expansion. The matcher checks for competing
core expressions/statements and rejects overlapping syntax rather than
overriding a core form. Replayed layout bodies reject extensions explicitly
until the layout execution path can consume expanded AST rather than raw tokens.

The Syntax SDK now has named/repeated capture queries, typed recipe handles for
expressions, statements, blocks and generated symbols, and builders for fresh
locals/references, assignments, calls as statements, block construction,
while/for/if control flow. Worker handles encode the request generation; stale
handles are rejected and wire references remain backwards-only checked indices.
Generated local identities use an unspellable compiler-owned namespace derived
from the invocation and symbol handle, not collision-prone generated user
identifiers. Backend local names encode these internal keys, and normal local
scope resolution assigns semantic LocalIds. User-spliced blocks retain their
ordinary names; nested generated loops cannot capture a user local of the same
hint. This is a restricted local hygiene model; definition-site module bindings,
arbitrary declaration generation, binding-aware quotation and typed/free-variable
reflection still need design and implementation. Captured syntax can be
rearranged or duplicated by a macro; the macro library is responsible for
its intended evaluation/control-flow semantics. Full expansion provenance
stacks and arbitrary generated extension nodes are not yet implemented.

The integration fixture now uses three separately authored Eido workers:
pipeline operators; arithmetic operators and product notation; a list category,
sum notation, shared-prefix application form and a hygienic twice statement.
Arithmetic's product production references the forms library's qualified
Items category. The native result is 174 (25 + 64 + 16 + 25 + 20 + 24).
The twice fixture uses nested loops and a user variable named index, with
generated counters created through Syntax.freshSymbol("index").
No syntax-specific compiler branch or target macro dependency is used.

Verification: 147 frontend tests including 11 new general grammar tests,
and seven native syntax integration tests pass on Linux. The integration
tests include trust denial, generated semantic errors, independent operator
conflicts, worker failures, stale handles and missing category providers.
The full compiler test aggregate type-checks; LSP builds; concurrency task
integration passes under both GC and RC. The full regression suite is not run,
and five previously reported baseline assertions remain unresolved. No native
Windows/macOS execution or compile-time performance acceptance yet.

Still pending: general declaration/type/parameter productions, complete
hygiene and semantic SDK, declaration and typed elaboration, callable references
with arbitrary arity and CPS, quotation and remaining standard syntax libraries,
fully extension-aware LSP/formatter, and compile-time dependency/trust graph
support for extension definitions themselves. This is a working subset of the
approved integrated campaign, not completion of the milestone.

## Implementation ledger: first Semantic SDK and typed expression expansion

Typed expression productions are registered through
`Grammar.typedProduction(identity, pattern)`. Untyped expansion binds the
authorized transformer to its pending AST node; ordinary module qualification,
visibility validation, generic specialization and conservative self/result
classification traverse the captured operands. The semantic analyzer invokes
the transformer on demand in its actual local scope, after resolving concrete
nominal and callable signatures. Expected result context is passed when
available. The worker receives immutable, checked capture metadata only,
never compiler symbol-table or HIR addresses.

`compiler/compile_time/api/syntax/Semantic.eido` exposes typeName, typeKind,
isOptional, bindingKind, expectedType, callableName, callableKind, ownerType,
parameterCount/parameterType, returnType, isNative, and instance-field
count/name/type for a checked class value. Named call captures are resolved
by the ordinary call/method analyzers (including void calls for reflection);
local optional proofs and concrete generic arguments are respected. Instance
field schema is checked against resolved-use directory authorization before
exposure; Storage internals are excluded. A capture with inaccessible schema
is conservatively rejected, even if the worker would not inspect its fields.
The compiler uses the ordinary directory HIR visitor for captured expressions
and call results before worker execution, including captures that will be
discarded. This is read-only schema reflection, not declaration generation,
final suspension/effect analysis or target layout reflection.

The protocol tags typed requests separately. Semantic queries reject untyped
requests and generated/stale handles. In-session recipe cache keys include
all visible semantic facts and expected type; different concrete specializations
of one source invocation cannot share incompatible recipes. Added scalar
literal builders (integer, Boolean, floating, String). Typed recipes may
construct literals, unary/binary expressions and splice already authorized
capture expressions. They cannot introduce new names, calls, statements,
declarations or fresh nominal identities after source-level qualification.
The generated AST is reanalyzed using the normal expected-type and optional
conversion rules. This first typed subset only produces scalar results
(primitive/String, with normal optional semantics); bare-binding root results
are conservatively rejected. This avoids bypassing existing AST-sensitive
copy/ref and Storage ownership validation. Further typed expansion work must
establish a safe qualification/specialization/ownership path for introduced
declarations and nominal values before broadening that boundary. Callable
reflection does not execute the captured application call; only expressions
spliced into emitted code execute on the target. Captures are analyzed before
expansion even if the worker ultimately discards them.

Method classification conservatively retains instance classification if a
capture references self, even if the worker discards it. Typed work has a
semantic analysis budget. Existing untyped expansions can carry pending typed
nodes through structured splicing. There is still no general typed statement,
type or declaration elaboration, definition-site library reference resolution,
full contract/effect/layout reflection, or function-reference representation.

Native fixture tests/integration/typed_syntax/ uses a real Eido reflection
library to inspect local/parameter and optional types, two concrete Box<T>
specializations, instance-field schemas, top-level/static/instance/interface
call signatures (including a discarded void call), expected Byte context,
and emits both String and arithmetic expressions, including nested typed and untyped expansion. Expected output 317 under
both GC and RC; the discarded mutation is not executed. Six native tests
passed, including invalid captures, expected-type mismatch, directory access
denial despite a discarded call, forbidden introduced calls, and nominal
identity rejection. Tests are registered in the integration runner.
Regression verification: all 147 frontend tests, seven existing native syntax
integration tests, six typed integration tests and concurrency task integration
under GC and RC passed. Full compiler test aggregate type-checks and LSP builds.
Full suite execution, previous baseline assertion fixes, portability and
performance acceptance remain outstanding.

## Implementation ledger: pre-semantic declaration generation

Added `Grammar.declarationProduction(identity, pattern)` and
`Grammar.typeReference(captureName)`. Declaration forms are contextual
identifier-anchored top-level productions; core declaration keywords are
reserved, and competing declaration matches or complete core top-level calls
are rejected. Type captures parse ordinary recursive Eido TypeRef trees,
including generic applications and optionality. This is a type capture API,
not yet a grammar extension at arbitrary type positions. Expression and
statement productions reject direct or indirect type captures in this slice.
Parsing records pending declarations in the source Program, without invoking
transformers until the entire project's sources have parsed.

The structured SDK can build a function declaration with a captured name,
captured result type (or zero for void), and body; add typed parameters,
require/ensure clauses; construct a class, add instance fields, methods,
implemented interfaces and invariants; and build return statements.
`MacroHost.finishDeclarationExpansion` publishes the declaration result.
The compiler validates recipe kinds, backward references, scope/phase and
size budgets, clones mutable declaration trees, and accepts exactly one
core function or class per top-level invocation. Declaration builders
cannot run in typed expression expansion, introduce native declarations,
or create arbitrary imports or compiler configuration. Visible names must
be captured source identifiers, explicitly binding in the use-site
declaration. No arbitrary source strings are parsed as generated code.

Generated declarations are inserted before module architecture resolution
and generic specialization. They receive ordinary consumer module ownership
and source spans. Expanded source units are checked again against the normal
file-category rules (main alone, one nominal declaration per non-function
file, etc.). Existing qualification, visibility, class/interface conformance,
contracts, memory provenance, effect analysis and backend stages are reused.
This is deliberately a pre-semantic declaration phase, not demand-driven
typed helper generation. Compiler-private generated declaration identities,
expression-to-declaration helper emission, definition-site library bindings,
arbitrary type productions and safe nominal-valued typed expansion remain open.

Fixture tests/integration/declaration_syntax/ demonstrates an Eido-written
library defining `define add(Int a, Int b) returns Int require [a >= 0] { ... }`,
`record Counter implements Reader [Int value] method get(Int offset) returns Int { ... }`,
and a generated function returning Box<Int>?. Expected native result 24
under GC and RC. Tests cover invalid return types, interface conformance,
file organization, duplicate names, runtime contract enforcement, class
return ownership and unknown captured types. Five new grammar tests cover
pending declaration staging, whole-project parse-before-expand, core keyword
and top-level call conflicts, ambiguous matches and type capture restrictions.
The integration suite is registered in the parallel runner.
Verification: 152 frontend tests, 37 module-architecture cases, eight
native declaration tests, seven existing untyped syntax tests and six typed
syntax tests passed. Concurrency task integration passed under GC and RC;
compiler test aggregate type-checks and LSP builds. Full suite execution,
previous baseline assertion fixes, cross-platform runs and performance
acceptance remain outstanding. No commit.

## Implementation ledger: demand-driven private scalar helper functions

Typed expression transformers can now return a structured private-function
recipe using Syntax.helperParameter(capture), Syntax.helperCall(capture),
and Syntax.privateFunction(expression). A helper parameter refers to a
previously checked original value capture; repeated references to that
capture share one parameter. Referenced captures are passed in source
capture order, evaluating each exactly once at runtime. Unreferenced
captures are checked but not evaluated. The helperCall builder can
reinvoke an already resolved top-level callable with explicitly supplied
arguments; capturing the original call for its identity does not execute it.
The helper body cannot contain raw caller expressions, arbitrary new
identifiers, nominal or Storage parameters/results, or arbitrary newly
introduced call targets. The recipe decoder tracks capture and private
parameter dependencies and rejects leaked private references. Captured
callable signatures must be scalar, and arguments and body result go
through the ordinary expression/expected-type analyzer in an isolated
scope. Helper creation can therefore respect concrete generic instantiations
and optional proofs without a whole-program reanalysis loop.

Private functions receive unique FunctionIds after the ordinary declarations
are reserved, and unspellable compiler-owned names. The analysis-local
registry is shared by methods, interface contracts and functions; emitted
HirFunction declarations are appended before whole-program effect validation.
Ordinary reachability, memory policy reflection, suspension inference, CPS
and backend code generation operate on the helpers without macro-specific
runtime code. Private helpers are excluded from preserve-user reachability
roots and tooling declaration indices; hover reports expanded expressions
rather than exposing the private call names. The current implementation
generates single-expression scalar helper bodies only, not arbitrary
statement-bodied functions or typed private classes. Parameters and
callable targets are restricted to scalar signatures; no new runtime nominal
identity, ownership or lifetime semantics are introduced.

The native private_helpers fixture exercises shared parameter references,
source-order evaluation of two side-effecting captures, generic Int/String
specializations, discarded captures, Byte contextual result typing, pure
contracts and invocation of a suspending function inside a generated helper
from a CPU task. Expected result 63 under GC and RC. Negative tests reject
raw caller captures, escaped helper parameters, nominal capture, incompatible
types/arguments and an effectful helper inside a contract. This is a partial
implementation of typed private declaration generation, not completion of
the general typed elaboration architecture.
Verification: seven private-helper integration tests passed, including explicit
suspension inference assertions for generated function and task entry, and
native execution under GC and RC. Regressions: 152 frontend, seven untyped,
six typed, eight declaration integration tests passed; concurrency task
integration passed under GC/RC, LSP builds, compiler aggregate type-checks.
Full suite, baseline assertion cleanup, cross-platform execution and performance
acceptance still pending. No commit.

## Implementation ledger: typed private interface adapters

Typed recipes now support Syntax.privateAdapter(expression) and
Syntax.adapterArgument(index), alongside helperParameter and helperCall.
An adapter requires an expected (possibly optional) interface type with
one value-returning method and scalar method parameters. That method's
resolved signature determines the generated implementation. Helper parameter
references become instance-field accesses; method arguments become isolated
compiler-owned parameter bindings. The generated class is exposed to the
caller only through the expected interface, never its private nominal name.

Original capture expressions are checked before the worker runs. Referenced
captures become fields, evaluated once in capture order. Scalar and interface
values can be captured; class values require an explicit copy/ref capture
validated by the ordinary relationship analyzer. This excludes Storage
copy/reference and preserves the normal prohibition on copying class graphs
that own Storage. Class captures are deliberately not accepted implicitly,
even for fresh expressions in this initial adapter API. The existing
helperCall mechanism invokes an already resolved top-level callable with
explicit arguments; adapter calls may accept non-Storage nominal parameters
and return non-Storage nominal results. Ordinary method return provenance
checking rejects returning an existing class identity as detached.

Private classes and methods use ordinary class schema, conformance, method
analysis and inherited contracts, via a local nominal registry overlay.
Private method IDs are allocated after reserving all source method IDs.
The nominal identity is derived from the invocation location, specialized
owner, expected interface and validated recipe/facts, using a stable digest
with full-key collision verification. This is needed across base/runtime
reanalyzes so memory metadata continues to refer to the correct type.
Equivalent same-site declarations are reused; recursive generation is
rejected. Completed HIR classes enter the normal contract/effect, memory
policy, reachability, interface dispatch, CPS and backend pipeline.
Private declarations are not source-visible or user reachability roots.

The native fixture tests/integration/private_adapters/ includes six
generated implementations, ordinary Operation dispatch, a TaskBody<Int>
that invokes a suspending function, explicit ref/copy capture of a mutable
class and a task capturing that class by ref. Expected result 78 under GC
and RC. The user-side capture expressions run only once; call witnesses
are inspected without executing their original calls. Negative cases cover
missing expected interfaces, implicit class capture, invalid parameter
indices, raw caller captures, incompatible result types, direct Storage
ref captures, and inherited require/ensure enforcement.

This is an interface-adapter subset, not general private class generation.
Multiple-method interfaces, arbitrary method/statement bodies, native
declarations, uncontextualized interface inference, explicit interface
type selection, direct call-argument extraction, receiver-bound invocation
and definition-site library references remain outstanding. The sample
taskAdapter [makeTask(0), nextValue()] uses a checked callable witness and
separate captured argument; it is not the final spawn API.
Verification: nine private-adapter integration tests passed, including native
GC/RC and suspension inference, explicit copy/ref and Storage rejection, and
inherited pre/postcondition failures. Regression: 152 frontend, seven untyped
syntax, six typed syntax, eight declaration and seven private-helper tests
passed; concurrency task integration passed under GC/RC; aggregate compiler
tests type-check; LSP builds. The standard-library SHA-1 digest dependency
emits a Nim deprecation warning but adds no external package requirement.
Full suite execution, existing baseline assertion cleanup, cross-platform
runs and compile-time performance acceptance remain outstanding. No commit.

## Implementation ledger: call extraction, void adapters and function references

The working tree had already extended private adapters with Semantic.argument
and Syntax.capturedCall before the current verification pass. Resolved call
argument HIR (including contextual types) is exposed as request-scoped child
captures. Source capture order, not handle creation order, determines field
evaluation; arguments are evaluated once and the call itself is deferred.
Single-method void interface adapters can emit a callable body. Existing
class identities still need explicit copy/ref; raw Storage cannot be captured.
The expanded private-adapter suite verifies zero arity, Byte contextual
arguments, mixed direct/child captures and void effects under GC/RC.

Core first-class named Eido function references are operational. See
docs/features/function-references.md. Structural signatures are carried
through ordinary generic specialization, the first backend uses allocation-free
int64 selectors and ordinary HIR dispatchers, and conservative effects and
CPS see all address-taken targets of the signature. The verification pass
added direct instance/class-owned callable field invocation, grouped optional
function reference types, explicit raw Storage rejection and invalid-selector
traps, including when a callback signature has no address-taken target.
Nine function reference tests pass under GC/RC with native output 109.

A further generic adapter SDK extension adds Syntax.adapterResult() and
Syntax.withResultField(construction, name, value). The construction marker
is private to the adapter recipe and resolves only to its already checked
declared concrete result class. No arbitrary nominal name is introduced;
normal class construction validates field names, types and ownership.
The private-adapter fixture defines a contextual spawn [ordinaryCall(...)]
form which constructs the TaskResult fields as library code and uses the
resolved invocation as its value. This is an experimental library-defined
task-body notation used inside Tasks<T>.cpu(...), not a finalized stdlib
spawn submission API. Normal returns are wrapped as success; cancellation
and failure policy remain the responsibility of the existing runtime and
application semantics. Bound-method capture, indirect-call decomposition,
full private class/statement generation, definition-site binding hygiene,
general type grammar, quotation/lambda libraries and extension-aware
tooling remain outstanding.
Verification: 17/17 private-adapter tests passed, including actual generated
spawn wrappers around unchanged Int-returning functions and a suspending
function, native result 23 under GC and RC, and invalid result-field/type
rejection. Nine function-reference cases passed with native output 109
under both policies. 152 frontend tests, six typed-syntax integration
cases and concurrency task integration passed in the preceding regression
run; compiler aggregate type-check and LSP build passed. Final adapter SDK
changes type-check and pass the private-adapter suite. Full regression,
platform and performance acceptance remain open; no commit.

## Implementation ledger: library-defined lexical scopes and lambdas

The generic Grammar.scopedProduction(identity, pattern, parameters, bindings,
values, body) API labels four named grammar capture roles. The parser checks
that binders are identifiers, names are unique across parameter/capture roles,
capture names and value expressions are paired, and exactly one expression
body is present. Ordinary expression productions are unaffected. The parser
stores explicit lexical-scope metadata, not a lambda-specific AST kind.
Untyped expansion, module qualification and source-use validation distinguish
outer capture expressions from binders and the deferred body. Qualification
respects lexical shadowing; generic specialization preserves scope metadata.
The typed worker receives checked capture facts and opaque syntax facts for
the binders/body; Syntax.scopedAdapter() requests elaboration of that scope.
A regular typed production cannot request scoped elaboration.

The body is resolved in an isolated scope, with compiler-only method parameter
identities and explicit receiver fields. Outer locals and self/result cannot
be referenced implicitly. Capture initializers are evaluated once, in source
order, in the enclosing scope, even if an explicit capture is unused. Scalar
and function references are copied as values; class identities require
ordinary copy/ref semantics. Capture aliases may shadow enclosing locals
without altering initializer resolution. Direct Storage capture is rejected.
Normal source/module access checks, type checking, class/method analysis,
interface contracts, memory metadata and suspension/effect analysis still apply.
Private adapter identity includes a structural encoding of the rewritten
body, independent of host reference addresses.

The fixture library defines contextual syntax:
- lambda (x) => x * x
- lambda [offset = base] (x) => x + offset
- lambda [c = ref counter] (x) => c.value + x
- lambda [c = copy counter] (x) => c.value + x

An expected single-method interface supplies parameter/result types and
the compiler generates a private implementation. Interface methods can
take ordinary nominal and function-valued parameters, excluding direct
Storage. A noncapturing body can instead elaborate to a named compiler-private
function reference with an expected structural function signature, including
void callable bodies; direct Storage parameters and nominal results remain
restricted in this path. No managed closure allocation is needed for that
noncapturing reference. A capturing lambda requires the interface
representation; the existing allocation-free function reference ABI is not
changed. No inference without expected type, implicit captures, statement/block
lambda bodies, nested typed productions in a scoped body, mutable captured
scalar cells, or separately linked closure ABI in this slice. Ordinary
untyped syntax expansion in the body is supported. The lambda library is
currently an explicitly trusted integration fixture, not an automatically
activated embedded SDK provider.

tests/integration/lambda_syntax/ demonstrates private interface closures,
capture alias shadowing, nominal parameters, copy/ref behavior, captured
callback fields, noncapturing higher-order references, void callback bodies
and a generated suspending TaskBody<Int>. Native expected result 113 under
GC and RC. Tests are registered in the integration runner. Scope and
ownership errors, signature mismatch, missing context and trust denial
are tested. This is a scoped-expression subset of the approved syntax
architecture, not completion of arbitrary typed declarations or quotation.
Verification: 11/11 scoped lambda tests passed with native result 113 under
GC and RC. Regressions: 152 frontend, nine function-reference, seven untyped,
six typed and 17 private-adapter integration tests passed; compiler test
aggregate type-checks and LSP builds. Full regression, portability and
performance acceptance remain outstanding. No commit.

## Implementation ledger: provider-bound calls and expression quotation

Syntax.definitionCall(name) introduces a top-level function call bound to
the authorized syntax provider's module, not a caller-local spelling.
Compiler-owned AST metadata records the provider; the worker cannot choose
a different module. Ordinary module qualification resolves the provider's
canonical function identity, requires explicit syntax activation, and applies
directory access using the provider manifest's root as the definition context.
Arguments are still qualified in their original caller scope. The marker
survives generic specialization and scoped expression rewriting. Normal
semantic analysis checks the resolved signature and argument types; the
initial boundary admits primitive/String (including optional) signatures
and non-native targets only. Internal functions do not become publicly
callable by ordinary source syntax. Effect and suspension analysis see the
ordinary resolved HIR call. This is provider-level definition-site hygiene,
not a general binding-identity implementation for every declaration kind.

Syntax.quoteExpression(templateText), Syntax.withSplice(quotation, name,
expression), and Syntax.instantiateQuote(quotation) implement structured
expression templates. The compiler parses one bounded core expression,
accepting literals, unary/binary operations, provider-bound top-level calls,
and explicit splice(name) holes. Each splice inserts a cloned original AST
subtree; inserted names are not rewritten into the provider namespace.
Free template identifiers, duplicate/missing/unused holes, trailing tokens,
and unsupported syntax are rejected. Repeated holes intentionally repeat
the expression's evaluation, unlike explicit helper parameters that
capture once. The recipe decoder enforces bounded text/tokens and a shared
quotation materialization budget. No raw source insertion into the target,
no target dependency on the worker. The template text is supplied through
an SDK API, not yet language-level quote { ... } syntax.

This slice is untyped quotation only; typed-phase new calls, definition-site
nominal references, local declarations/binder-aware statement and declaration
quotation, full expansion provenance and quotation of extension grammar
remain outstanding. Definition context is the provider root, not the exact
lexical scope of an arbitrary worker source file. The provider may access
other internal directories only through its ordinary adoption declarations.
Native worker trust remains explicit and is not sandboxing.

tests/integration/quotation_syntax/ demonstrates same-named provider/caller
functions and local callable shadowing, direct definition-site calls, nested
splices, repeated evaluation, normal contracts, and a suspending provider
function called inside a task. Expected native result 159 under GC/RC.
Negative cases exercise missing provider names, unbound template identifiers,
invalid splice structure, type mismatch, private nominal signatures,
ordinary source visibility and directory access.
Verification: 11/11 quotation integration tests passed (native GC/RC result
159), 152 frontend tests, seven untyped syntax and 11 scoped lambda tests
passed; compiler aggregate type-checks and LSP builds. The nominal-signature
negative fixture was corrected to preserve its unrelated provider function.
Full regression, platform and performance acceptance remain pending. No commit.

## Implementation ledger: type grammar and embedded syntax providers

Grammar.typeProduction(identity, pattern) installs a contextual identifier-
anchored type-position production. Type productions accept declarative
literal/sequence/choice/optional/repeat/separated/lookahead/category patterns
and recursive typeReference captures, not expression, block or identifier
captures. Matching is transactional with the shared grammar budget, rejects
competing productions and core-type overlap, and records a pending TypeRef.
Transformers execute only after all project sources have parsed. Expansion
recurses through captured types and ordinary type trees, including function
parameters/results, fields, implemented interfaces, generic arguments,
construction/type-reference expressions, and declaration expansion captures.
Optional implementation restrictions are rechecked after lowering. Layout
replay remains restricted; interface extends currently uses its existing
identifier-only grammar.

MacroHost.finishTypeExpansion publishes a validated type recipe. The SDK
provides Syntax.optionalType, typeArgument, functionType, functionParameter
and functionResult. Generic bases must be captured core type references;
structural signatures can be assembled from type handles. Results are cloned
before qualification and specialization. No arbitrary new type names or
new semantic type kinds are introduced. Type forms are pre-semantic, not
type-dependent transformations. Type-only forms at arbitrary expression
atom/constructor starts are not supported; nested forms in ordinary generic
construction arguments are supported.

The embedded SDK catalog now distinguishes ordinary, policy, and syntax
source payloads. Syntax files become ModuleSpec.syntaxSources and never
enter the runtime source list. Four independent providers are shipped in
stdlib/syntax: types (Maybe[...] and Callable[...] => ...), lambda, pipeline,
and concurrency (spawn task-body notation). They use the same Eido
worker/registry protocol as external providers. A consumer opts in via
syntaxImports with canonical provider names and explicit --trust-syntax
arguments. No automatic activation or implicit trust for bundled providers.
The concurrency library creates a task body, not a standalone scheduling
expression. See stdlib/syntax/README.md for examples and limitations.

The SDK composition fixture tests all four providers in one native program
(48 under GC and RC), including generic optional construction, callback
fields, higher-order signatures, lambda, chained pipeline and a suspending
ordinary task call. Negative integration tests cover trust/activation,
unknown captured types and optional interface implementation. Frontend
tests cover nested types, whole-project parse-before-expand, competing
type rules, core overlap and forbidden value capture. Manifest and loader
expectations updated for the five new embedded module records (umbrella
plus four providers).
Verification: all five embedded SDK syntax integration tests passed, including
native GC/RC composition; 155 frontend, five module-loader, seven manifest,
eight declaration integration cases passed. Concurrency task integration
passed under GC/RC; compiler test aggregate type-checks and LSP builds.
Full regression, benchmarks, cross-platform execution and extension-aware
editor tooling remain outstanding. No commit.

**Policy update (2026-11-29):** the bundled reference-counting policy has been
removed. GC is the sole bundled automatic policy. Earlier RC test and benchmark
results above are historical; custom policy support remains available.


## Bounded v0 closure scope — 2026-11-29

The user approved finishing the existing foundation and deferring broader
compositional language extensibility until practical application development
establishes its need. Retain the small validated semantic core, explicit
activation/trust, library grammar composition and staged expansion. Do not
generalize the parser, add user-defined type/semantic rules, introduce effect
handlers, or implement modular metatheory as part of this milestone.

Generated recipe nodes now carry their qualified provider/rule identity in
the invocation SourceSpan. Structured compiler diagnostics include that
identity while retaining caller coordinates; captured/spliced user syntax
retains its original span. This is invocation attribution, not a complete
macro expansion stack or generated-source debugger. Worker protocol failures
also identify the qualified provider/rule. MacroHost.reject(String message)
allows a provider to reject an active request with its own nonempty diagnostic
(up to 4096 bytes). Rejection terminates the worker and fails the compilation;
it does not emit invalid target code or turn into a target exception.

Supported v0 hygiene consists of fresh generated local identities, explicit
captured names for source-visible declarations, provider-root scalar
definition-site calls and checked explicit lambda captures. Expression
quotation is restricted to the documented core subset; structured builders
remain available for statements, declarations and types. General binder-aware
statement/declaration quotation, arbitrary nominal definition-site binding,
full typed elaboration, block/nested typed closures, full expansion traces,
extension-specific formatting and enforced sandboxing remain deferred.
Explicit native trust is mandatory, including for bundled providers. The
foundation is experimental; these boundaries are deliberate rather than a
claim of unrestricted or production-safe metaprogramming.

Next planned ecosystem milestone: portable file-system APIs, streams and
asynchronous I/O, reusing the existing Storage and concurrency foundations.
Then extend collections/text as required, serialization, HTTP/HTTPS/TLS and
database/application-framework capabilities through concrete use cases.

Closure verification: quotation 11/11, typed syntax 6/6, library syntax 8/8,
embedded syntax 5/5, compiler and LSP type checks passed. One stale diagnostic
assertion was updated for qualified rule attribution and rerun successfully.
All seven Linux concurrency integration suites passed. Full regression and
performance benchmarks were not rerun for this closure; native non-Linux
execution remains unverified.

## Lexical grammar and bounded checked regions — 2026-12-01

The in-progress flow migration adds provider-local grammar regions.
Grammar.regionBlock(captureName, regionName) activates rules only while
parsing the captured braced block; regionProduction, typedRegionProduction
and regionStatementProduction restrict existing production kinds to that
region. Ordinary expansion semantics and explicit activation/trust remain.
These rules expand individually, not retained markers for an enclosing
typed transform.

Grammar.typedBlockProduction(identity, pattern, bodyCapture) initially
accepts exactly one ordinary block. The compiler analyzes the block
provisionally, then sends a bounded, recursive snapshot to the worker.
Semantic.regionRoot/regionKind/regionRole/regionType/regionCallable/
regionBinding/regionChildCount/regionChildAt inspect checked structure.
Binding tokens are equality-only and request-scoped. The provider returns a
conditional statement recipe through finishStatementExpansion; it may reuse
the entire original block and introduce hygienic locals/ordinary expressions.
The replacement undergoes ordinary checking in the original lexical context.
No nested typed block transformations, arbitrary subtree rewriting, new
loop barriers, retained marker annotations or new typed nominal declarations
in this slice. This is not the completed flow migration.
See tests/integration/lexical_syntax/provider/Extension.eido and
flow-metaprogramming-implementation-plan.md.
