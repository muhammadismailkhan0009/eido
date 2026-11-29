# Executable continuation integration

This directory is deliberately independent of the program emitter and scheduler.
Nothing activates CPS compilation merely by importing it.

## Compiler API

1. Infer suspension with the existing `inferSuspension`, then call
   `lowerContinuation(functionOrMethod, summary)` and `emitContinuation(graph, options)`.
   The emitter validates the graph with `computeLiveness` and emits executable Nim.
2. Include/import `runtime.nim` in the generated module and emit the ordinary
   type, expression, field, native, String, optional and invariant helpers used by
   the HIR. Its relative import currently resolves Storage from this source tree;
   an installed/native-support pipeline must copy/rewrite that import appropriately.
3. Set `CpsEmissionOptions.name` to a unique valid Nim identifier, `resultType`
   to the callable result, and `parameters` to ordered receiver/parameter slot IDs.
   The output exports `<name>Frame` and
   `<name>Start(parent, destination, roots, p<slotId>...)`. A value-returning
   entry takes a **typed result pointer**. Void entries take a nullable pointer.
   Fields `s<slotId>` preserve each HIR slot's exact generated Nim type.
4. Supply `launch(term, destination): string`. It receives the normalized
   `ctSuspendCall`/`ctSuspendMethod` and a typed destination expression (`addr f.sN`,
   or `nil` for a discarded result). Render receiver/arguments with `renderExpr`.
   Generated launch code runs with `raw`, `f`, and `current` in scope. The emitter
   already advanced the caller's PC to its resume target.

For a nested call, launch code sets `current = childStart(raw, destination,
raw.roots, arguments...)` then returns `caContinue`. For a primitive suspension,
register the wait and save the typed destination, then return `caPark`. Immediate
completion writes the destination and returns `caContinue`. Discarded results
must tolerate `nil`. Launch code must always return an action. Interface calls
need the integration layer's typed implementation-to-entry dispatcher; they must
not fall back to the ordinary synchronous interface wrapper.

Emit forward declarations for mutually recursive entries before their definitions.
For example, an Int entry with parameter slot 0 uses:

```nim
proc childStart*(parent: ptr CpsFrame, destination: ptr int64,
                 roots: CpsRootHook, p0: int64): ptr CpsFrame
```

`statementContext` supplies the existing owner/invariant helpers for field writes.
Field mutation without an owner is rejected. If lowering sets
`invariantReceiverSlot`, `invariantCheck` is mandatory and runs after postconditions
on normal return. Preconditions run once at entry. Contracts use the existing
always-enabled trap emitter. `cleanup` is optional Nim source, with typed `f` in
scope; it runs on return, cancellation and unwinding, before root deregistration.
It must not raise. Source locals can be accessed as `f.s<slotId>`.

## Runtime ownership and roots

`allocateCpsFrame[T]` allocates aligned, zeroed backing through existing raw
Storage and preserves its allocation base for release. The first frame field is
always `CpsFrame`. Frames are linked through parent pointers. The driver loops;
nested calls do not recurse on the Nim stack. Completed children write the parent
slot before cleanup and release. `runCps(current)` returns false when parked and
true when the entire chain completes. `cancelCps(current)` destroys the complete
chain. Runtime exceptions also unwind it through `finally`; fatal process aborts
cannot provide cleanup guarantees.

Each identity-bearing class/interface slot, String handle and result slot has a
stable address registered before publication and deregistered before release.
`CpsRootHook(frame, slot, id, register)` must not raise. Result slot ID is -1. Dispatch by `frame.layout`, the generated callable name (ordinary slot IDs are
only callable-local). The adapter must
use semantic type metadata from the graph to interpret the address. Registration
is an **address-root** contract: the collector adapter must observe current values
at those addresses, including writes by external call completion. A snapshot of
the initial value is insufficient. RC adapters must also account for overwritten
values; this emitter does not automatically emit the existing policy binding-write
notifications. Missing root hooks for identity or String frames trap at entry.

The destination of a top-level identity result must already be rooted by its owner.
A nested destination is held by the parent frame. Publish only initialized/rooted
frames. Exactly one logical context may run or modify a chain at a time. Before
resume, complete the result write and remove the wait registration with the
scheduler's required synchronization. Before cancellation, quiesce all pending
completion writers. Do not resume a parked frame until its operation completes.
The driver itself provides no scheduler lock, wait arbitration, cancellation race
protocol, collector coordination or cross-thread safety.

All slots are conservatively retained until frame destruction. Liveness is
validated, but slots are not minimized or cleared at lexical exits. This can retain
objects longer than their source scope. Explicit resource/Storage close remains
source-owned; resetting a payload is not an implicit Eido resource close.

## Standalone regression

From the repository root:

```sh
XDG_CACHE_HOME=/tmp/eido-cps-cache nim c -r --hints:off \
  --out:/tmp/eido-cps-test \
  compiler/tests/backend/nim/emitter/cps/test_executable.nim
XDG_CACHE_HOME=/tmp/eido-cps-cache \
  EIDO_CPS_NIM_FLAGS='-d:release --mm:arc' /tmp/eido-cps-test
```

The test constructs resolved HIR, infers suspension, lowers it, emits a temporary
Nim program, compiles and executes that program. It checks evaluation order across
suspension, loop continue/break, branches, nested return, typed parameters/results,
repeated suspend/resume, cancellation, contracts and abnormal cleanup, 5,000 nested
calls, root registration/deregistration and short circuiting. Root tests use an
integer-backed nominal test type and a recording hook, not a real GC/RC collector.
No production scheduler, interface dispatcher, OS-thread execution, installed SDK,
real collector stress or cross-platform support is established by this test.
