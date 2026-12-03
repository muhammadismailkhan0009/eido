## Resolves Eido-selected generic program-event bindings to ordinary Eido methods.
## The compiler validates the generic event contract but never chooses memory-policy behavior.

import std/strutils
import ../../../compile_time/instrumentation_model
import ../../../hir/program as hirProgram
import ../../../hir/declarations as hirDeclarations
import ../../../source/span
import ../../../types/[function_result, method_kind, model]
import names

type
  RuntimeBindings* = object
    bindingEnter*: string
    bindingWrite*: string
    bindingLeave*: string
    metadataType*: string
    metadataField*: string
    objectAcquire*: string
    temporaryEnter*: string
    temporaryLeave*: string
    statementBoundary*: string
    invariantEnter*: string
    invariantLeave*: string
    invariantClear*: string
    programExit*: string
    contextEnter*: string
    contextLeave*: string
    contextSuspend*: string
    contextResume*: string
    collectionRequested*: string
    bindingAddressEnter*: string

  BindingContract = object
    parameters: seq[EidoType]
    result: FunctionResult

## Returns the typed handler contract for one policy-neutral compiler event.
proc bindingContract(eventName: string): BindingContract =
  case eventName
  of "bindingEnter", "bindingAddressEnter":
    BindingContract(parameters: @[etInt], result: singleResult(etInt))
  of "bindingWrite":
    BindingContract(parameters: @[etInt, etInt], result: noResult())
  of "bindingLeave":
    BindingContract(parameters: @[etInt], result: noResult())
  of "typeMetadata":
    BindingContract(parameters: @[etInt, etInt], result: noResult())
  of "fieldMetadata":
    BindingContract(parameters: @[etInt, etInt, etInt, etBool], result: noResult())
  of "objectAcquire":
    BindingContract(parameters: @[etInt, etInt, etInt], result: singleResult(etInt))
  of "temporaryEnter", "temporaryLeave", "executionBoundary", "programExit":
    BindingContract(parameters: @[], result: noResult())
  of "invariantEnter", "invariantLeave", "contextEnter", "contextLeave",
      "contextSuspend", "contextResume":
    BindingContract(parameters: @[etInt], result: noResult())
  of "collectionRequested":
    BindingContract(parameters: @[], result: singleResult(etBool))
  of "invariantClear":
    BindingContract(parameters: @[etInt], result: singleResult(etBool))
  else:
    raise newException(
      ValueError,
      "compiler invariant: unknown memory-policy event contract '" & eventName & "'"
    )

## Reports whether one callable result matches the policy event result contract.
proc sameResult(actual, expected: FunctionResult): bool =
  if actual.kind != expected.kind:
    return false
  case expected.kind
  of frNone:
    true
  of frSingle:
    actual.typ == expected.typ

## Validates one selected handler against the stable typed event contract.
proc validateBindingSignature(
  methodDecl: hirDeclarations.HirMethod,
  eventName,
  reference: string
) =
  if methodDecl.kind != mkStatic:
    raise newException(
      ValueError,
      "memory policy handler '" & reference & "' for event '" & eventName &
        "' must be a static Eido method"
    )

  let contract = bindingContract(eventName)
  if methodDecl.parameters.len != contract.parameters.len:
    raise newException(
      ValueError,
      "memory policy handler '" & reference & "' has wrong parameter count for event '" &
        eventName & "'"
    )
  for index, parameter in methodDecl.parameters:
    if parameter.typ != contract.parameters[index]:
      raise newException(
        ValueError,
        "memory policy handler '" & reference & "' has incompatible parameter " &
          $index & " for event '" & eventName & "'"
      )
  if not sameResult(methodDecl.result, contract.result):
    raise newException(
      ValueError,
      "memory policy handler '" & reference & "' has incompatible result for event '" &
        eventName & "'"
    )

## Resolves one class-qualified policy handler from the selected policy runtime.
proc resolveBinding(
  program: hirProgram.HirProgram,
  eventName,
  reference: string
): string =
  if reference.len == 0:
    return ""

  let separator = reference.rfind('.')
  if separator <= 0 or separator == reference.high:
    raise newException(
      ValueError,
      "memory policy handler reference must use 'Class.method': '" & reference & "'"
    )
  let ownerName = reference[0 ..< separator]
  let methodSourceName = reference[separator + 1 .. ^1]

  var found = false
  for classDecl in program.classes:
    if not classDecl.span.isMemoryPolicyRuntime:
      continue
    let localClassName =
      if '.' in classDecl.typ.className:
        classDecl.typ.className[classDecl.typ.className.rfind('.') + 1 .. ^1]
      else:
        classDecl.typ.className
    if classDecl.sourceName != ownerName and
        classDecl.typ.className != ownerName and
        localClassName != ownerName:
      continue
    for methodDecl in classDecl.methods:
      if methodDecl.sourceName != methodSourceName:
        continue
      if found:
        raise newException(
          ValueError,
          "duplicate memory-policy runtime binding '" & reference & "'"
        )
      found = true
      validateBindingSignature(methodDecl, eventName, reference)
      result = methodName(
        methodDecl.methodId,
        methodDecl.ownerType.className,
        methodDecl.sourceName
      )

  if not found:
    raise newException(
      ValueError,
      "missing selected memory-policy runtime handler '" & reference & "'"
    )

## Resolves the Eido-selected instrumentation plan against ordinary runtime methods.
proc bindRuntimeInstrumentation*(
  program: hirProgram.HirProgram,
  plan: CompileTimeInstrumentationPlan
): RuntimeBindings =
  RuntimeBindings(
    bindingEnter: program.resolveBinding("bindingEnter", plan.bindingEnter),
    bindingWrite: program.resolveBinding("bindingWrite", plan.bindingWrite),
    bindingLeave: program.resolveBinding("bindingLeave", plan.bindingLeave),
    metadataType: program.resolveBinding("typeMetadata", plan.metadataType),
    metadataField: program.resolveBinding("fieldMetadata", plan.metadataField),
    objectAcquire: program.resolveBinding("objectAcquire", plan.objectAcquire),
    temporaryEnter: program.resolveBinding("temporaryEnter", plan.temporaryEnter),
    temporaryLeave: program.resolveBinding("temporaryLeave", plan.temporaryLeave),
    statementBoundary: program.resolveBinding(
      "executionBoundary", plan.statementBoundary
    ),
    invariantEnter: program.resolveBinding("invariantEnter", plan.invariantEnter),
    invariantLeave: program.resolveBinding("invariantLeave", plan.invariantLeave),
    invariantClear: program.resolveBinding("invariantClear", plan.invariantClear),
    programExit: program.resolveBinding("programExit", plan.programExit),
    contextEnter: program.resolveBinding("contextEnter", plan.contextEnter),
    contextLeave: program.resolveBinding("contextLeave", plan.contextLeave),
    contextSuspend: program.resolveBinding("contextSuspend", plan.contextSuspend),
    contextResume: program.resolveBinding("contextResume", plan.contextResume),
    collectionRequested: program.resolveBinding("collectionRequested", plan.collectionRequested),
    bindingAddressEnter: program.resolveBinding("bindingAddressEnter", plan.bindingAddressEnter)
  )

## Serialize policy bookkeeping and coordinate collection only when every
## registered mutator is quiescent. A bounded cooperative rendezvous avoids
## deadlocking on foreign blocking code or a temporary-expression region.
proc renderSerializedBindings(bindings: var RuntimeBindings): string =
  let original = bindings
  result.add """
import std/[locks, os]
var eidoPolicyLock: Lock
initLock(eidoPolicyLock)
var eidoWorldActive, eidoWorldTemporaryCount: int
var eidoWorldGeneration, eidoWorldBoundaries: int64
var eidoWorldRequested: bool
var eidoWorldContext {.threadvar.}: int64
var eidoWorldPaused {.threadvar.}: bool
var eidoWorldTemporaryDepth {.threadvar.}: int
var eidoWorldUnsafeDepth {.threadvar.}: int
var eidoWorldInvariants {.threadvar.}: seq[int64]

# All these state transitions are serialized with policy events. A mutator
# must publish every root before becoming quiescent.
proc eidoWorldCollectLocked() =
  if eidoWorldActive == 0:
    if eidoWorldTemporaryCount == 0:
      $BOUNDARY
    eidoWorldRequested = false

proc eidoWorldEnter(identity: int64) =
  acquire(eidoPolicyLock)
  defer: release(eidoPolicyLock)
  doAssert eidoWorldContext == 0
  eidoWorldContext = identity
  eidoWorldPaused = false
  inc eidoWorldActive
  $ENTER(identity)

proc eidoWorldLeave() =
  acquire(eidoPolicyLock)
  defer: release(eidoPolicyLock)
  doAssert eidoWorldContext != 0 and not eidoWorldPaused
  doAssert eidoWorldTemporaryDepth == 0 and eidoWorldUnsafeDepth == 0
  $LEAVE(eidoWorldContext)
  eidoWorldContext = 0
  dec eidoWorldActive
  eidoWorldCollectLocked()

proc eidoWorldPauseLocked() =
  doAssert eidoWorldContext != 0 and not eidoWorldPaused
  $SUSPEND(eidoWorldContext)
  eidoWorldPaused = true
  dec eidoWorldActive
  eidoWorldCollectLocked()

proc eidoWorldResumeLocked() =
  doAssert eidoWorldContext != 0 and eidoWorldPaused
  $RESUME(eidoWorldContext)
  eidoWorldPaused = false
  inc eidoWorldActive

proc eidoWorldPause(): bool =
  if eidoWorldContext == 0 or eidoWorldPaused or eidoWorldUnsafeDepth != 0:
    return false
  acquire(eidoPolicyLock)
  defer: release(eidoPolicyLock)
  eidoWorldPauseLocked()
  true

proc eidoWorldResume(paused: bool) =
  if paused:
    acquire(eidoPolicyLock)
    defer: release(eidoPolicyLock)
    eidoWorldResumeLocked()

proc eidoWorldBoundary() =
  # A CPS block can have unpublished intermediate slot writes; the generated
  # runner prevents policy callbacks until it publishes all frame bindings.
  if eidoWorldUnsafeDepth != 0 or nativeSchedulerLockHeld() or
      eidoWorldTemporaryDepth != 0 or eidoWorldPaused:
    return
  acquire(eidoPolicyLock)
  if eidoWorldContext == 0:
    if eidoWorldActive == 0 and eidoWorldTemporaryCount == 0:
      $BOUNDARY
    release(eidoPolicyLock)
    return
  if eidoWorldTemporaryCount != 0:
    release(eidoPolicyLock)
    return
  if eidoWorldActive == 1:
    eidoWorldPauseLocked()
    eidoWorldResumeLocked()
    release(eidoPolicyLock)
    return
  inc eidoWorldBoundaries
  if not eidoWorldRequested and eidoWorldBoundaries >= 256:
    eidoWorldBoundaries = 0
    inc eidoWorldGeneration
    eidoWorldRequested = true
  if not eidoWorldRequested:
    release(eidoPolicyLock)
    return
  let generation = eidoWorldGeneration
  let started = eido_native_method_NativeSync_monotonicTicks()
  eidoWorldPauseLocked()
  while eidoWorldRequested and eidoWorldGeneration == generation:
    if eido_native_method_NativeSync_monotonicTicks() - started >= 2000000 or
        eidoWorldTemporaryCount != 0:
      # No forced interruption: an uncooperative context prevents this cycle,
      # but never holds the other mutators indefinitely.
      eidoWorldRequested = false
      break
    release(eidoPolicyLock)
    sleep(0)
    acquire(eidoPolicyLock)
  eidoWorldResumeLocked()
  release(eidoPolicyLock)

proc eidoWorldTemporaryEnter() =
  acquire(eidoPolicyLock)
  defer: release(eidoPolicyLock)
  inc eidoWorldTemporaryDepth
  inc eidoWorldTemporaryCount
  $TEMPENTER

proc eidoWorldTemporaryLeave() =
  acquire(eidoPolicyLock)
  defer: release(eidoPolicyLock)
  doAssert eidoWorldTemporaryDepth > 0
  $TEMPLEAVE
  dec eidoWorldTemporaryDepth
  dec eidoWorldTemporaryCount

proc eidoWorld_eido_native_method_NativeScheduler_pause(milliseconds: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeScheduler_pause(milliseconds)

proc eidoWorld_eido_native_method_NativeResources_pause(milliseconds: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeResources_pause(milliseconds)

proc eidoWorld_eido_native_method_NativeScheduler_waitWork() =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeScheduler_waitWork()

proc eidoWorld_eido_native_method_NativeScheduler_waitPolicy(policy: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeScheduler_waitPolicy(policy)

proc eidoWorld_eido_native_method_NativeScheduler_waitChange(observed, timeoutMs: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeScheduler_waitChange(observed, timeoutMs)

proc eidoWorld_eido_native_method_NativeSockets_waitReady(descriptor: int64,
    writing: bool, observed, timeoutMs: int64): int64 =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeSockets_waitReady(descriptor, writing, observed, timeoutMs)

proc eidoWorld_eido_native_method_NativeIoJobs_run(handle: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeIoJobs_run(handle)

proc eidoWorld_eido_native_method_NativeWorkers_park(address: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeWorkers_park(address)

""".replace("$BOUNDARY", if original.statementBoundary.len > 0: original.statementBoundary & "()" else: "discard").
    replace("$ENTER", original.contextEnter).replace("$LEAVE", original.contextLeave).
    replace("$SUSPEND", original.contextSuspend).replace("$RESUME", original.contextResume).
    replace("$TEMPENTER", if original.temporaryEnter.len > 0: original.temporaryEnter & "()" else: "discard").
    replace("$TEMPLEAVE", if original.temporaryLeave.len > 0: original.temporaryLeave & "()" else: "discard")
  bindings.statementBoundary = "eidoWorldBoundary"
  bindings.temporaryEnter = "eidoWorldTemporaryEnter"
  bindings.temporaryLeave = "eidoWorldTemporaryLeave"
  for event, target in fieldPairs(bindings):
    if event notin ["statementBoundary", "temporaryEnter", "temporaryLeave"] and target.len > 0:
      let handler = target
      let wrapper = "eido_concurrent_" & event
      let contract = bindingContract(
        if event == "metadataType": "typeMetadata"
        elif event == "metadataField": "fieldMetadata"
        else: event)
      result.add "proc " & wrapper & "("
      var arguments = ""
      for index, typ in contract.parameters:
        if index > 0:
          result.add ", "
          arguments.add ", "
        let argument = "arg" & $index
        arguments.add argument
        result.add argument & ": " & (if typ == etBool: "bool" else: "int64")
      result.add ")"
      if contract.result.kind == frSingle:
        result.add ": " & (if contract.result.typ == etBool: "bool" else: "int64")
      result.add " =\n  acquire(eidoPolicyLock)\n  defer: release(eidoPolicyLock)\n"
      case event
      of "invariantEnter":
        result.add "  " & handler & "(" & arguments & ")\n"
        result.add "  eidoWorldInvariants.add arg0\n"
      of "invariantLeave":
        result.add "  doAssert eidoWorldInvariants.len > 0 and eidoWorldInvariants[^1] == arg0\n"
        result.add "  eidoWorldInvariants.setLen(eidoWorldInvariants.len - 1)\n"
        result.add "  " & handler & "(" & arguments & ")\n"
      of "invariantClear":
        result.add "  result = arg0 notin eidoWorldInvariants\n"
      else:
        result.add "  "
        if contract.result.kind == frSingle: result.add "result = "
        result.add handler & "(" & arguments & ")\n"
      target = wrapper

## Policy-neutral coordination for policies whose normal callbacks are safe on
## distinct mutators. Only context transitions and actual collection requests
## enter the world mutex. No GC-specific compiler decisions are made.
proc renderConcurrentBindings*(bindings: var RuntimeBindings, parallel: bool): string =
  if not parallel: return renderSerializedBindings(bindings)
  let original = bindings
  result.add """
import std/[locks, os]
var eidoPolicyLock: Lock
initLock(eidoPolicyLock)
var eidoWorldActive: int
var eidoWorldGeneration: int64
var eidoWorldRequested: bool
var eidoWorldContext {.threadvar.}: int64
var eidoWorldPaused {.threadvar.}: bool
var eidoWorldTemporaryDepth {.threadvar.}: int
var eidoWorldUnsafeDepth {.threadvar.}: int
var eidoWorldPollCountdown {.threadvar.}: int

proc eidoWorldCollectLocked() =
  if eidoWorldActive == 0:
    if $REQUEST(): $BOUNDARY()
    eidoWorldRequested = false

proc eidoWorldEnter(identity: int64) =
  acquire(eidoPolicyLock)
  defer: release(eidoPolicyLock)
  doAssert eidoWorldContext == 0
  eidoWorldContext = identity
  inc eidoWorldActive
  $ENTER(identity)

proc eidoWorldLeave() =
  acquire(eidoPolicyLock)
  defer: release(eidoPolicyLock)
  doAssert eidoWorldContext != 0 and not eidoWorldPaused
  doAssert eidoWorldTemporaryDepth == 0 and eidoWorldUnsafeDepth == 0
  $LEAVE(eidoWorldContext)
  eidoWorldContext = 0
  dec eidoWorldActive
  eidoWorldCollectLocked()

proc eidoWorldPauseLocked() =
  doAssert eidoWorldContext != 0 and not eidoWorldPaused
  $SUSPEND(eidoWorldContext)
  eidoWorldPaused = true
  dec eidoWorldActive
  eidoWorldCollectLocked()

proc eidoWorldResumeLocked() =
  doAssert eidoWorldContext != 0 and eidoWorldPaused
  $RESUME(eidoWorldContext)
  eidoWorldPaused = false
  inc eidoWorldActive

proc eidoWorldPause(): bool =
  if eidoWorldContext == 0 or eidoWorldPaused or eidoWorldUnsafeDepth != 0 or
      eidoWorldTemporaryDepth != 0: return false
  acquire(eidoPolicyLock)
  defer: release(eidoPolicyLock)
  eidoWorldPauseLocked()
  true

proc eidoWorldResume(paused: bool) =
  if paused:
    acquire(eidoPolicyLock)
    defer: release(eidoPolicyLock)
    eidoWorldResumeLocked()

proc eidoWorldBoundarySlow() =
  # Ordinary boundaries only read the policy's atomic request flag.
  if eidoWorldUnsafeDepth != 0 or nativeSchedulerLockHeld() or
      eidoWorldTemporaryDepth != 0 or eidoWorldPaused or not $REQUEST(): return
  acquire(eidoPolicyLock)
  defer: release(eidoPolicyLock)
  if not $REQUEST(): return
  if eidoWorldContext == 0:
    eidoWorldCollectLocked()
    return
  if not eidoWorldRequested:
    inc eidoWorldGeneration
    eidoWorldRequested = true
  let generation = eidoWorldGeneration
  let started = eido_native_method_NativeSync_monotonicTicks()
  eidoWorldPauseLocked()
  while eidoWorldRequested and generation == eidoWorldGeneration:
    if eido_native_method_NativeSync_monotonicTicks() - started >= 2000000:
      # A mutator may be executing uncooperative native code or holding a
      # scheduler lock. Abort the rendezvous, not the pending GC request.
      eidoWorldRequested = false
      break
    release(eidoPolicyLock)
    sleep(0)
    acquire(eidoPolicyLock)
  eidoWorldResumeLocked()

# Poll at bounded intervals instead of crossing the policy ABI on every
# primitive assignment. Context pauses/leaves still service requests directly.
# A delayed poll only delays collection; it cannot make a live root disappear.
proc eidoWorldBoundary() {.inline.} =
  dec eidoWorldPollCountdown
  if eidoWorldPollCountdown <= 0:
    eidoWorldPollCountdown = 32
    eidoWorldBoundarySlow()

proc eidoWorldTemporaryEnter() {.inline.} =
  inc eidoWorldTemporaryDepth
  $TEMPENTER

proc eidoWorldTemporaryLeave() {.inline.} =
  doAssert eidoWorldTemporaryDepth > 0
  $TEMPLEAVE
  dec eidoWorldTemporaryDepth

proc eidoWorld_eido_native_method_NativeScheduler_pause(milliseconds: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeScheduler_pause(milliseconds)

proc eidoWorld_eido_native_method_NativeResources_pause(milliseconds: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeResources_pause(milliseconds)

proc eidoWorld_eido_native_method_NativeScheduler_waitWork() =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeScheduler_waitWork()

proc eidoWorld_eido_native_method_NativeScheduler_waitPolicy(policy: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeScheduler_waitPolicy(policy)

proc eidoWorld_eido_native_method_NativeScheduler_waitChange(observed, timeoutMs: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeScheduler_waitChange(observed, timeoutMs)

proc eidoWorld_eido_native_method_NativeSockets_waitReady(descriptor: int64,
    writing: bool, observed, timeoutMs: int64): int64 =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeSockets_waitReady(descriptor, writing, observed, timeoutMs)

proc eidoWorld_eido_native_method_NativeIoJobs_run(handle: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeIoJobs_run(handle)

proc eidoWorld_eido_native_method_NativeWorkers_park(address: int64) =
  let paused = eidoWorldPause()
  defer: eidoWorldResume(paused)
  eido_native_method_NativeWorkers_park(address)

""".replace("$REQUEST", original.collectionRequested).
    replace("$BOUNDARY", original.statementBoundary).
    replace("$ENTER", original.contextEnter).replace("$LEAVE", original.contextLeave).
    replace("$SUSPEND", original.contextSuspend).replace("$RESUME", original.contextResume).
    replace("$TEMPENTER", if original.temporaryEnter.len > 0: original.temporaryEnter & "()" else: "discard").
    replace("$TEMPLEAVE", if original.temporaryLeave.len > 0: original.temporaryLeave & "()" else: "discard")
  bindings.statementBoundary = "eidoWorldBoundary"
  bindings.temporaryEnter = "eidoWorldTemporaryEnter"
  bindings.temporaryLeave = "eidoWorldTemporaryLeave"
