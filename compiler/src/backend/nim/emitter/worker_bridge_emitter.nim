## Typed bridge from an SDK worker interface to a portable native worker.
## No source-visible executable pointer or untyped callback conversion exists.
import std/strutils
import ../../../hir/program
import ../../../types/[model, function_result]
import ../../../compile_time/instrumentation_model
import names
import runtime_bindings
import type_emitter

const WorkerOwner = "eido.stdlib.concurrency.NativeWorkers"
const WorkerContract = "eido.stdlib.concurrency.WorkerEntry"

## hasWorkerBridge participates in worker bridge emitter processing.
proc hasWorkerBridge*(program: HirProgram): bool =
  for owner in program.classes:
    if owner.sourceName == WorkerOwner:
      return true

## renderWorkerBridge participates in worker bridge emitter processing.
proc renderWorkerBridge*(program: HirProgram, bindings: RuntimeBindings,
                         plan: CompileTimeInstrumentationPlan): string =
  for owner in program.classes:
    if owner.sourceName.startsWith("eido.stdlib.concurrency.TaskValues<") or
        owner.sourceName.startsWith("eido.stdlib.resources.ResourceValues<"):
      for methodDecl in owner.methods:
        if methodDecl.sourceName == "unreachable":
          result.add "proc " & nativeMethodName(owner.sourceName, methodDecl.sourceName) &
            "(): " & renderType(methodDecl.result.typ) & " = raise newException(AssertionDefect, \"unreachable flow value\")\n"
        else:
          result.add "proc " & nativeMethodName(owner.sourceName, methodDecl.sourceName) &
            "(value: " & renderType(methodDecl.parameters[0].typ) & "): " &
            renderType(methodDecl.result.typ) & " = value\n"
  let runtimeContract = "eido.stdlib.concurrency.ExecutionRuntime"
  for owner in program.classes:
    if owner.sourceName == "eido.stdlib.concurrency.NativeRuntimeIdentity":
      result.add "proc eido_native_method_NativeRuntimeIdentity_identity(runtime: " &
        interfaceName(runtimeContract) & "): int64 =\n"
      if plan.supportsManagedConcurrentExecution:
        result.add "  eidoMemoryPayloadAt(" & interfacePayloadName(runtimeContract) &
          ", runtime)[].eido_receiver\n"
      else:
        result.add "  int64(0)\n"
  if not program.hasWorkerBridge:
    return
  if not plan.supportsManagedConcurrentExecution:
    result.add "proc eido_native_method_NativeWorkers_supported(): bool = false\n"
    result.add "proc eido_native_method_NativeWorkers_start(address: int64, body: " &
      interfaceName(WorkerContract) & "): bool = false\n"
    result.add "proc eido_native_method_NativeWorkers_join(address: int64): int64 = int64(-7)\n"
    return
  result.add "proc eido_native_method_NativeWorkers_supported(): bool = true\n"
  # Validate the trusted entry shape before generating representation-dependent
  # glue. Interface resolution still validates each concrete implementation.
  var found = false
  for contract in program.interfaces:
    if contract.sourceName == WorkerContract:
      if contract.methods.len != 1 or contract.methods[0].sourceName != "run" or
          contract.methods[0].parameterTypes.len != 0 or
          contract.methods[0].result.kind != frSingle or
          contract.methods[0].result.typ != etInt:
        raise newException(ValueError, "invalid internal worker entry contract")
      found = true
  if not found:
    raise newException(ValueError, "missing internal worker entry contract")
  let dispatch = interfaceDispatchName(WorkerContract, "run")
  result.add """
proc eidoTypedWorkerEntry(context: pointer) {.nimcall, gcsafe.} =
  let worker = cast[ptr NativeEidoWorker](context)
  # Eido's policy-neutral events and Storage are synchronized explicitly.
  # Nim's GC does not own any Eido identity or worker record.
  {.cast(gcsafe).}:
    eidoWorldEnter(int64(cast[uint](worker)))
    defer: eidoWorldLeave()
    worker.status = $DISPATCH(worker.body)

proc eido_native_method_NativeWorkers_start(address, body: int64): bool =
  let worker = eidoWorkerAt(address)
  if eidoWorkerStarted(worker): return false
  worker.body = body
  worker.status = int64(-1)
  worker.root = $ENTER(body)
  if startWorker(worker.worker, eidoTypedWorkerEntry, worker):
    return true
  $LEAVE(worker.root)
  worker.body = 0
  false

proc eido_native_method_NativeWorkers_join(address: int64): int64 =
  let worker = eidoWorkerAt(address)
  if not eidoWorkerStarted(worker): return int64(-7)
  let paused = eidoWorldPause()
  let joined = joinWorker(worker.worker)
  eidoWorldResume(paused)
  if not joined: return int64(-7)
  result = worker.status
  # Preserve all published values until the worker is completely quiescent.
  $LEAVE(worker.root)
  worker.body = 0

""".replace("$DISPATCH", dispatch).replace("$ENTER", bindings.bindingEnter).
      replace("$CONTEXTENTER", bindings.contextEnter).
      replace("$CONTEXTLEAVE", bindings.contextLeave).
      replace("$LEAVE", bindings.bindingLeave)
