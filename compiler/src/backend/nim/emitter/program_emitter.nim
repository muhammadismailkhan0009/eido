## Renders a complete HIR program to Nim, including runtime-backed object representation and the temporary main harness.

import std/strutils
import ../../../hir/program as hirProgram
import ../../../hir/declarations as hirDeclarations
import ../../../hir/copy_usage
import ../../../compilation/plan
import ../../../compile_time/instrumentation_model
import ../../../semantic/symbols/ids
import ../../../types/[function_result, model, storage]
import ../../../source/span
import names
import interface_emitter
import nominal_type_emitter
import class_copy_emitter
import method_emitter
import function_emitter
import invariant_emitter
import storage_support
import representation_support
import memory_metadata_emitter
import object_runtime_emitter
import class_state_emitter
import runtime_bindings
import copy_runtime_bindings
import copy_runtime_emitter
import string_runtime_bindings
import string_runtime_emitter
import value_semantics_emitter
import worker_bridge_emitter
import cps_bridge_emitter
import expression_emitter

## Renders the full HIR program plus generic compiler memory metadata to Nim source.
proc emitNim*(
  program: hirProgram.HirProgram,
  plan: CompilationPlan
): string =
  let previousCallRoots = explicitCallRoots
  explicitCallRoots = program.hasWorkerBridge and plan.instrumentation.supportsManagedConcurrentExecution
  defer: explicitCallRoots = previousCallRoots
  result.add "import std/options\n"
  let runtimeBackedObjects = plan.memory.types.len > 0
  var runtimeBindings =
    if runtimeBackedObjects:
      bindRuntimeInstrumentation(program, plan.instrumentation)
    else:
      RuntimeBindings()

  var ordinaryClasses: seq[hirDeclarations.HirClass]
  var runtimeClasses: seq[hirDeclarations.HirClass]
  for classDecl in program.classes:
    if classDecl.span.isHiddenRuntime and
        not isConcreteStorageTypeName(classDecl.sourceName):
      runtimeClasses.add classDecl
    else:
      ordinaryClasses.add classDecl

  let stringRuntimeEnabled = program.hasStringRuntime
  let copyRuntimeEnabled = program.hasCopyRuntime
  let copySupportRequired = program.usesClassCopy

  var hasStorage = false
  for classDecl in program.classes:
    if isConcreteStorageTypeName(classDecl.sourceName) or classDecl.representation.kind == vrComposite:
      hasStorage = true
      break
  if hasStorage:
    result.add "import eido_storage\n"

  var hasNativeDeclarations = false
  for fn in program.functions:
    if fn.isNative:
      hasNativeDeclarations = true
      break

  if not hasNativeDeclarations:
    for classDecl in program.classes:
      for methodDecl in classDecl.methods:
        if methodDecl.isNative and
            not isConcreteStorageTypeName(classDecl.sourceName):
          hasNativeDeclarations = true
          break
      if hasNativeDeclarations:
        break

  if hasNativeDeclarations:
    result.add "import eido_native\n"

  result.add "\n"
  result.add renderNominalTypes(program.interfaces, ordinaryClasses, plan.memory)
  result.add renderRepresentationSupport(ordinaryClasses)
  result.add renderMemoryMetadata(plan.memory, program.interfaces)

  # Runtime-backed generated helpers may call ordinary Eido runtime methods, so
  # all Eido-bodied methods are forward-declared before helper emission.
  for classDecl in program.classes:
    for methodDecl in classDecl.methods:
      if not methodDecl.isNative:
        result.add renderMethodSignature(methodDecl) & "\n"

  for fn in program.functions:
    if not fn.isNative:
      result.add renderSignature(fn) & "\n"

  result.add "\n"
  let concurrentWorld = program.hasWorkerBridge and plan.instrumentation.supportsManagedConcurrentExecution
  if concurrentWorld:
    result.add renderConcurrentBindings(runtimeBindings, plan.instrumentation.parallelBindings)
    result.add """
template eidoMemoryRootArgument(tokens, count, value: untyped): untyped =
  block:
    let rootedArgument = value
    tokens[count] = $ENTER(rootedArgument)
    inc count
    rootedArgument
template eidoMemoryRootedCall(capacity: static[int], body: untyped): untyped =
  block:
    var eidoCallRoots {.inject.}: array[capacity, int64]
    var eidoCallRootCount {.inject.}: int
    defer:
      for index in 0..<eidoCallRootCount:
        $LEAVE(eidoCallRoots[index])
    body
""".replace("$ENTER", runtimeBindings.bindingEnter).replace("$LEAVE", runtimeBindings.bindingLeave)

  elif hasNativeDeclarations:
    result.add "template eidoWorld_eido_native_method_NativeScheduler_pause(ms: int64) = eido_native_method_NativeScheduler_pause(ms)\n"
    result.add "template eidoWorld_eido_native_method_NativeResources_pause(ms: int64) = eido_native_method_NativeResources_pause(ms)\n"
    result.add "template eidoWorld_eido_native_method_NativeScheduler_waitWork() = eido_native_method_NativeScheduler_waitWork()\n"
    result.add "template eidoWorld_eido_native_method_NativeScheduler_waitPolicy(policy: int64) = eido_native_method_NativeScheduler_waitPolicy(policy)\n"
    result.add "template eidoWorld_eido_native_method_NativeScheduler_waitChange(observed, timeoutMs: int64) = eido_native_method_NativeScheduler_waitChange(observed, timeoutMs)\n"
    result.add "template eidoWorld_eido_native_method_NativeSockets_waitReady(descriptor: int64, writing: bool, observed, timeoutMs: int64): int64 = eido_native_method_NativeSockets_waitReady(descriptor, writing, observed, timeoutMs)\n"
    result.add "template eidoWorld_eido_native_method_NativeIoJobs_run(handle: int64) = eido_native_method_NativeIoJobs_run(handle)\n"
    result.add "template eidoWorld_eido_native_method_NativeWorkers_park(address: int64) = eido_native_method_NativeWorkers_park(address)\n"
  result.add renderStorageSupport(ordinaryClasses, plan.memory)
  if stringRuntimeEnabled:
    result.add renderStringRuntimeSupport(program)
  result.add renderValueSemanticsSupport(program)
  if copyRuntimeEnabled:
    result.add renderCopyRuntimeSupport(program)
  if runtimeBackedObjects:
    result.add "template eidoMemoryPayloadAt(T: typedesc, identity: untyped): untyped =\n"
    result.add "  cast[ptr T](cast[uint](identity))\n"
    result.add "template eidoMemoryPresent(identity: int64): bool = identity != int64(0)\n"
    result.add "template eidoMemoryGet(identity: int64): int64 =\n"
    result.add "  block:\n"
    result.add "    if identity == int64(0):\n"
    result.add "      raise newException(AssertionDefect, \"optional identity value is absent\")\n"
    result.add "    identity\n"
    if runtimeBindings.temporaryEnter.len > 0 and
        runtimeBindings.temporaryLeave.len > 0:
      result.add "template eidoMemoryTemporaryScope(body: untyped): untyped =\n"
      result.add "  block:\n"
      result.add "    " & runtimeBindings.temporaryEnter & "()\n"
      result.add "    defer:\n"
      result.add "      " & runtimeBindings.temporaryLeave & "()\n"
      result.add "    body\n\n"
    else:
      result.add "template eidoMemoryTemporaryScope(body: untyped): untyped = body\n\n"
  else:
    result.add "template eidoMemoryTemporaryScope(body: untyped): untyped = body\n\n"

  result.add renderClassStateDeclarations(program.classes, runtimeBackedObjects)
  result.add renderClassRuntimeSupport(ordinaryClasses, plan.memory, runtimeBindings)
  if runtimeBackedObjects:
    result.add renderRuntimeInterfaceSupport(program.interfaces, runtimeBindings)
  result.add renderInterfaceDispatchers(
    program.interfaces,
    runtimeBackedObjects,
    runtimeBindings
  )
  if copySupportRequired:
    result.add renderClassCopiers(ordinaryClasses, plan.memory)

  result.add renderClassInvariantCheckers(ordinaryClasses)
  result.add renderInlineStorageWrites(
    ordinaryClasses, plan.memory, copySupportRequired
  )
  result.add renderInterfaceUpcasts(
    program.interfaces,
    runtimeBackedObjects,
    runtimeBindings
  )
  result.add renderClassInterfaceAdapters(
    program.interfaces,
    ordinaryClasses,
    runtimeBackedObjects,
    runtimeBindings
  )

  result.add renderWorkerBridge(program, runtimeBindings, plan.instrumentation)
  result.add renderCpsBridge(program, runtimeBindings, plan.instrumentation)

  # Compiler-runtime class state bootstraps before generic program metadata/value
  # reporting, preventing runtime implementation state from reporting itself.
  result.add renderClassStateInitializers(runtimeClasses, false)
  if runtimeBackedObjects:
    result.add renderMemoryMetadataInitializers(
      plan.memory,
      ordinaryClasses,
      program.interfaces,
      runtimeBindings
    )
  if concurrentWorld:
    result.add "eidoWorldEnter(-nativeWorkerId())\n"
  result.add renderClassStateInitializers(
    ordinaryClasses,
    runtimeBackedObjects,
    runtimeBindings
  )

  for classDecl in program.classes:
    for methodDecl in classDecl.methods:
      if not methodDecl.isNative:
        result.add renderMethod(
          methodDecl,
          classDecl.invariants.len > 0,
          plan.memory,
          runtimeBindings
        )
        result.add "\n"

  for fn in program.functions:
    if not fn.isNative:
      result.add renderFunction(fn, plan.memory, runtimeBindings)
      result.add "\n"

  if program.hasMain:
    var mainIndex = -1
    for index, fn in program.functions:
      if fn.functionId.value == program.mainFunctionId.value:
        mainIndex = index
        break

    let mainFn = program.functions[mainIndex]
    let mainName = functionName(mainFn.functionId, mainFn.sourceName)

    result.add "when isMainModule:\n"
    var flowFaults = false
    for owner in program.classes:
      if owner.sourceName == "eido.stdlib.concurrency.FlowScopes":
        flowFaults = true
    let mainPad = if flowFaults: "    " else: "  "
    if flowFaults:
      result.add "  var eido_flow_exit = 0\n  try:\n"
    if mainFn.result.kind == frNone:
      result.add mainPad & mainName & "()\n"
    elif stringRuntimeEnabled and mainFn.result.typ.kind == etkString:
      result.add mainPad & "let eido_runtime_main_result = " & mainName & "()\n"
      result.add mainPad & "echo " & stringToNativeName() & "(eido_runtime_main_result)\n"
    elif runtimeBackedObjects or stringRuntimeEnabled:
      result.add mainPad & "let eido_runtime_main_result = " & mainName & "()\n"
      result.add mainPad & "echo eido_runtime_main_result\n"
    else:
      result.add mainPad & "echo " & mainName & "()\n"

    if flowFaults:
      result.add "  except EidoFlowFault as fault:\n    stderr.writeLine(fault.msg)\n    eido_flow_exit = 1\n"

    # Quiesce all Eido-owned worker pools before policy/String shutdown.
    for owner in program.classes:
      if owner.sourceName == "eido.stdlib.concurrency.RuntimeRegistry":
        for methodDecl in owner.methods:
          if methodDecl.sourceName == "shutdownAll":
            result.add "  " & methodName(methodDecl.methodId, owner.sourceName,
              methodDecl.sourceName) & "()\n"
    if concurrentWorld:
      result.add "  eidoWorldLeave()\n"
    if runtimeBackedObjects and runtimeBindings.programExit.len > 0:
      result.add "  " & runtimeBindings.programExit & "()\n"
    if stringRuntimeEnabled:
      result.add "  " & stringShutdownName() & "()\n"
    if flowFaults:
      result.add "  if eido_flow_exit != 0: quit(eido_flow_exit)\n"

## Preserves low-level emitter tests/callers that intentionally bypass compiler metadata execution.
proc emitNim*(program: hirProgram.HirProgram): string =
  emitNim(program, CompilationPlan())
