## Production task-entry lowering. Ordinary callers retain the direct ABI;
## compute and I/O task entries select typed continuations through interface
## dispatch. The Eido scheduler, not this bridge, owns admission and requeue.
import std/[sets, tables, strutils, algorithm, sequtils]
import ../../../hir/[program, declarations, expressions]
import ../../../hir/continuations/lowering
import ../../../semantic/effects/suspension/[inference, call_graph]
import ../../../semantic/symbols/ids
import ../../../types/[model, function_result, method_kind]
import ../../../compile_time/instrumentation_model
import names, type_emitter, expression_emitter, normal_exit, runtime_bindings
import cps/emitter

const
  runnerPrefix = "eido.stdlib.concurrency.NativeTaskRunner<"
  taskPrefix = "eido.stdlib.concurrency.TaskBody<"
  executionOwner = "eido.stdlib.concurrency.Execution"
  schedulerOwner = "eido.stdlib.concurrency.NativeScheduler"
  socketOwner = "eido.stdlib.network.NativeSockets"
  resourcesOwner = "eido.stdlib.resources.NativeResources"
  fileOwner = "eido.stdlib.filesystem.NativeFiles"
  cpsRuntimeSource = staticRead("../../../../../stdlib/native/nim/eido_cps.nim")

## cpsName participates in cps bridge emitter processing.
proc cpsName(key: CallableKey): string =
  "eidoCps" & (if key.kind == ckFunction: "Fn" else: "Method") & $key.id

## cpsDispatch participates in cps bridge emitter processing.
proc cpsDispatch(owner, name: string): string =
  interfaceDispatchName(owner, name) & "_cps"

## destinationType participates in cps bridge emitter processing.
proc destinationType(r: FunctionResult): string =
  if r.kind == frSingle: "ptr " & renderType(r.typ) else: "pointer"

## entrySignature participates in cps bridge emitter processing.
proc entrySignature(name: string, graph: ContinuationGraph, options: CpsEmissionOptions): string =
  result = "proc " & name & "Start*(parent: ptr CpsFrame, destination: " &
    destinationType(options.resultType) & ", roots: CpsRootHook"
  for id in options.parameters:
    result.add ", p" & $id & ": " & renderType(graph.slots[id].typ)
  result.add "): ptr CpsFrame\n"

## hasTaskRunner participates in cps bridge emitter processing.
proc hasTaskRunner*(program: HirProgram): bool =
  for owner in program.classes:
    if owner.sourceName.startsWith(runnerPrefix): return true

## renderCpsBridge participates in cps bridge emitter processing.
proc renderCpsBridge*(program: HirProgram, bindings: RuntimeBindings,
                      plan: CompileTimeInstrumentationPlan): string =
  if not program.hasTaskRunner: return
  if not plan.supportsManagedConcurrentExecution:
    for owner in program.classes:
      if not owner.sourceName.startsWith(runnerPrefix): continue
      for meth in owner.methods:
        result.add "proc " & nativeMethodName(owner.sourceName, meth.sourceName) &
          "(" & meth.parameters[0].sourceName & ": " & renderType(meth.parameters[0].typ) & ")"
        if meth.result.kind == frSingle: result.add ": " & renderType(meth.result.typ)
        result.add " = raise newException(AssertionDefect, \"concurrent task policy unavailable\")\n"
    return

  let addressRoots = plan.parallelBindings and bindings.bindingAddressEnter.len > 0
  let graph = buildCallGraph(program)
  var seeds: seq[CallableKey]
  var primitives: Table[CallableKey, string]
  var methods: Table[CallableKey, HirMethod]
  var functions: Table[CallableKey, HirFunction]
  var invariantOwners: HashSet[string]
  var checkpoint = ""
  var cancellation = ""
  for fn in program.functions: functions[functionKey(fn.functionId)] = fn
  for owner in program.classes:
    if owner.invariants.len > 0: invariantOwners.incl owner.sourceName
    for meth in owner.methods:
      let key = methodKey(meth.methodId)
      methods[key] = meth
      if owner.sourceName == executionOwner and meth.sourceName == "isCancellationRequested":
        cancellation = methodName(meth.methodId, owner.sourceName, meth.sourceName)
      if owner.sourceName == executionOwner and meth.sourceName == "checkpoint":
        checkpoint = methodName(meth.methodId, owner.sourceName, meth.sourceName)
      if (owner.sourceName == schedulerOwner and meth.sourceName in ["pause", "waitChange"]) or
          (owner.sourceName == resourcesOwner and meth.sourceName == "pause") or
          (owner.sourceName == executionOwner and meth.sourceName in ["yield", "sleep"]) or
          (owner.sourceName == socketOwner and meth.sourceName in ["waitReady", "connect", "listen"]) or
          (owner.sourceName == fileOwner and meth.sourceName in ["open", "transfer", "seek", "size", "truncate", "sync", "close", "pathOp", "stat", "resolvePath", "dirOpen", "dirNext", "dirClose", "tempOpen", "tempDirectory", "transferAt"]):
        seeds.add key
        primitives[key] = meth.sourceName
  if checkpoint.len == 0:
    # A specialized task program with no waits may not retain Execution.checkpoint.
    checkpoint = "eidoCpsNoCheckpoint"
    result.add "proc eidoCpsNoCheckpoint(): int64 = " & (if cancellation.len > 0: "(if " & cancellation & "(): int64(-2) else: int64(0))" else: "int64(0)") & "\n"
  let summary = inferSuspension(program, seeds)
  # Keep only suspendable entries reachable from actual task interfaces.
  # Ordinary controller and scheduler methods use the direct ABI.
  var needed: HashSet[CallableKey]
  var dynamic: HashSet[InterfaceCallKey]
  var queue: seq[CallableKey]
  template visit(k: CallableKey) =
    if summary.maySuspend(k) and k notin needed and k notin primitives:
      needed.incl k
      queue.add k
  for intf in program.interfaces:
    if intf.sourceName.startsWith(taskPrefix):
      let d: InterfaceCallKey = (intf.sourceName, "run")
      dynamic.incl d
      for k in graph.implementations.getOrDefault(d): visit(k)
  var cursor = 0
  while cursor < queue.len:
    let k = queue[cursor]
    inc cursor
    let facts = graph.facts[k]
    for callee in facts.callees: visit(callee)
    for d in facts.dynamicCalls:
      if summary.mayDispatchSuspend(d.owner, d.name):
        dynamic.incl d
        for impl in graph.implementations.getOrDefault(d): visit(impl)

  # Emit the private runtime in the generated module, so installed SDKs need
  # no checkout-relative import. Its Storage dependency is already present.
  result.add "\n" & cpsRuntimeSource.replace(
    "import eido_storage\nexport eido_storage\n", "") & "\n"
  result.add """
proc eidoCpsRoots(frame: ptr CpsFrame, slot: pointer, id: int, register: bool) {.nimcall, raises: [].} =
  {.cast(raises: []).}:
    if register:
      let entry = allocateCpsBinding()
      entry.slot = cast[ptr int64](slot)
      entry.token = $ENTER(entry.slot[])
      entry.next = frame.bindings
      frame.bindings = entry
    else:
      var link = addr frame.bindings
      while link[] != nil and link[].slot != cast[ptr int64](slot):
        link = addr link[].next
      doAssert link[] != nil
      let entry = link[]
      link[] = entry.next
      $LEAVE(entry.token)
      releaseCpsBinding(entry)

proc eidoCpsSync(frame: ptr CpsFrame) =
  var entry = frame.bindings
  while entry != nil:
    $WRITE(entry.token, entry.slot[])
    entry = entry.next

proc eidoCpsPark(raw: ptr CpsFrame, milliseconds: int64, destination: ptr int64, status: bool): CpsAction =
  if milliseconds < 0:
    if destination != nil: destination[] = int64(-7)
    return caContinue
  let now = eido_native_method_NativeSync_monotonicTicks() div 1000000
  raw.wait[].changePending = false
  raw.wait[].socketPending = false
  raw.wait[].wakeAt = now + min(milliseconds, high(int64) - now)
  raw.wait[].statusDestination = destination
  raw.wait[].statusPending = status
  caPark

proc eidoCpsWaitChange(raw: ptr CpsFrame, observed, timeoutMs: int64): CpsAction =
  if eido_native_method_NativeScheduler_generation() != observed or timeoutMs == 0:
    return caContinue
  let now = eido_native_method_NativeSync_monotonicTicks() div 1000000
  raw.wait[].socketPending = false
  raw.wait[].changePending = true
  raw.wait[].observedGeneration = observed
  raw.wait[].statusPending = false
  raw.wait[].wakeAt = if timeoutMs < 0: high(int64) else: now + min(timeoutMs, high(int64) - now)
  caPark

proc eidoCpsWaitSocket(raw: ptr CpsFrame, descriptor: int64, writing: bool,
    observed, timeoutMs: int64, destination: ptr int64): CpsAction =
  let status = $CHECKPOINT()
  if status != 0 or eido_native_method_NativeScheduler_generation() != observed or timeoutMs == 0:
    if destination != nil: destination[] = status
    return caContinue
  let now = eido_native_method_NativeSync_monotonicTicks() div 1000000
  raw.wait[].socketPending = true
  raw.wait[].socketReady = false
  raw.wait[].socketDescriptor = descriptor
  raw.wait[].socketWriting = writing
  raw.wait[].changePending = true
  raw.wait[].observedGeneration = observed
  raw.wait[].statusDestination = destination
  raw.wait[].statusPending = true
  raw.wait[].wakeAt = if timeoutMs < 0: high(int64) else: now + min(timeoutMs, high(int64) - now)
  caPark

proc eidoCpsSocketJob(raw: ptr CpsFrame, host: string, port, option: int64,
    listening: bool, destination: ptr int64): CpsAction =
  if $CHECKPOINT() != 0:
    if destination != nil: destination[] = -2
    return caContinue
  raw.wait[].nativeJob = eidoIoJobCreate(if listening: 1 else: 0, host, port, option, 0, false)
  raw.wait[].jobSubmitted = false
  raw.wait[].socketPending = false
  raw.wait[].changePending = false
  raw.wait[].statusPending = true
  raw.wait[].statusDestination = destination
  raw.wait[].wakeAt = high(int64)
  caPark

proc eidoCpsFileJob(raw: ptr CpsFrame, operation: int64, path: string,
    a, b, c: int64, flag: bool, destination: ptr int64, other = "", d = 0'i64): CpsAction =
  if operation notin [8'i64, 14'i64] and $CHECKPOINT() != 0:
    if destination != nil:
      destination[] = if operation in [3'i64, 17'i64]: packFileTransfer(-2, 0) else: -2
    return caContinue
  raw.wait[].nativeJob = eidoIoJobCreate(operation, path, a, b, c, flag, other, d)
  raw.wait[].jobSubmitted = false
  raw.wait[].socketPending = false
  raw.wait[].changePending = false
  raw.wait[].statusPending = true
  raw.wait[].statusDestination = destination
  raw.wait[].wakeAt = high(int64)
  caPark

type EidoTaskRunner = object
  base: CpsFrame
  current: ptr CpsFrame
  value: int64
  valueRoot: int64
  faultStatus, faultCode: int64
  wait: CpsWait
  arena: CpsArena

proc eidoTaskRunnerAt(handle: int64): ptr EidoTaskRunner =
  cast[ptr EidoTaskRunner](cast[uint](handle))

$BOUNDARYPROC
proc eidoTaskRunnerStep(handle: int64): bool =
  inc eidoWorldUnsafeDepth
  defer: dec eidoWorldUnsafeDepth
  let runner = eidoTaskRunnerAt(handle)
  if runner.current != nil and runner.current.wait[].statusPending:
    let frame = runner.current
    let status = $CHECKPOINT()
    if frame.wait[].nativeJob != 0:
      let value = eidoIoJobConsume(frame.wait[].nativeJob, status != 0, frame.wait[].statusDestination == nil)
      frame.wait[].nativeJob = 0
      if frame.wait[].statusDestination != nil: frame.wait[].statusDestination[] = value
    elif frame.wait[].statusDestination != nil: frame.wait[].statusDestination[] = status
    frame.wait[].statusPending = false
    frame.wait[].statusDestination = nil
  try:
    result = runCps(runner.current$BOUNDARYARG)
  except EidoFlowFault as fault:
    runner.faultStatus = fault.status
    runner.faultCode = fault.errorCode
    result = true
  $SYNCRUNNER

proc eidoTaskRunnerRelease(handle: int64) =
  let runner = eidoTaskRunnerAt(handle)
  doAssert runner.current == nil
  @RUNNER_RELEASE@
  releaseCpsArena(runner.arena)
  disposeCpsFrame(addr runner.base)

""".replace("$ENTER", bindings.bindingEnter).replace("$LEAVE", bindings.bindingLeave).
    replace("$WRITE", bindings.bindingWrite).replace("$CHECKPOINT", checkpoint).
    replace("$BOUNDARYPROC", if addressRoots:
      "proc eidoCpsBoundary() =\n  dec eidoWorldUnsafeDepth\n  defer: inc eidoWorldUnsafeDepth\n  eidoWorldBoundary()\n" else: "").
    replace("$BOUNDARYARG", if addressRoots: ", eidoCpsBoundary" else: "").
    replace("$SYNCRUNNER", if addressRoots: "discard" else: "eidoCpsSync(addr runner.base)").
    replace("@RUNNER_RELEASE@", if addressRoots: bindings.bindingLeave & "(runner.valueRoot)"
      else: "eidoCpsRoots(addr runner.base, addr runner.value, -1, false)")

  proc launch(term: ContinuationTerm, destination: string): string =
    var args: seq[string]
    var target = ""
    if term.kind == ctSuspendCall:
      target = cpsName(functionKey(term.call.functionId)) & "Start"
      for arg in term.call.arguments: args.add renderExpr(arg)
    else:
      let call = term.methodCall
      let k = methodKey(call.methodId)
      if call.dispatchKind == hmdInterface:
        target = cpsDispatch(call.ownerType.interfaceName, call.methodName)
      elif k in primitives:
        let name = primitives[k]
        if call.ownerType.className == fileOwner:
          var a = "int64(0)"
          var b = "int64(0)"
          var c = "int64(0)"
          var d = "int64(0)"
          var path = "\"\""
          var other = "\"\""
          var flag = "false"
          var operation = 0
          case name
          of "open":
            operation = 2
            path = stringToNativeName() & "(" & renderExpr(call.arguments[0]) & ")"
            a = renderExpr(call.arguments[1])
            b = renderExpr(call.arguments[2])
            flag = renderExpr(call.arguments[3])
          of "transfer":
            operation = 3
            a = renderExpr(call.arguments[0])
            b = renderExpr(call.arguments[1])
            c = renderExpr(call.arguments[2])
            flag = renderExpr(call.arguments[3])
          of "seek":
            operation = 4
            a = renderExpr(call.arguments[0])
            b = renderExpr(call.arguments[1])
            c = renderExpr(call.arguments[2])
          of "size":
            operation = 5
            a = renderExpr(call.arguments[0])
          of "truncate":
            operation = 6
            a = renderExpr(call.arguments[0])
            b = renderExpr(call.arguments[1])
          of "sync":
            operation = 7
            a = renderExpr(call.arguments[0])
            flag = renderExpr(call.arguments[1])
          of "close":
            operation = 8
            a = renderExpr(call.arguments[0])
          of "pathOp":
            operation = 9
            path = stringToNativeName() & "(" & renderExpr(call.arguments[0]) & ")"
            other = stringToNativeName() & "(" & renderExpr(call.arguments[1]) & ")"
            a = renderExpr(call.arguments[2])
          of "stat":
            operation = 10
            path = stringToNativeName() & "(" & renderExpr(call.arguments[0]) & ")"
            flag = renderExpr(call.arguments[1])
            a = renderExpr(call.arguments[2])
          of "resolvePath":
            operation = 11
            path = stringToNativeName() & "(" & renderExpr(call.arguments[0]) & ")"
            flag = renderExpr(call.arguments[1])
          of "dirOpen":
            operation = 12
            path = stringToNativeName() & "(" & renderExpr(call.arguments[0]) & ")"
          of "dirNext":
            operation = 13
            a = renderExpr(call.arguments[0])
          of "dirClose":
            operation = 14
            a = renderExpr(call.arguments[0])
          of "tempOpen", "tempDirectory":
            operation = if name == "tempOpen": 15 else: 16
            path = stringToNativeName() & "(" & renderExpr(call.arguments[0]) & ")"
          of "transferAt":
            operation = 17
            a = renderExpr(call.arguments[0])
            b = renderExpr(call.arguments[1])
            c = renderExpr(call.arguments[2])
            d = renderExpr(call.arguments[3])
            flag = renderExpr(call.arguments[4])
          else: raise newException(ValueError, "unknown file completion primitive")
          return "return eidoCpsFileJob(raw, int64(" & $operation & "), " & path &
            ", " & a & ", " & b & ", " & c & ", " & flag & ", " & destination & ", " & other & ", " & d & ")"
        if name in ["connect", "listen"]:
          return "return eidoCpsSocketJob(raw, " & stringToNativeName() & "(" &
            renderExpr(call.arguments[0]) & "), " & renderExpr(call.arguments[1]) & ", " &
            renderExpr(call.arguments[2]) & ", " & (if name == "listen": "true" else: "false") &
            ", " & destination & ")"
        if name == "waitReady":
          var rendered: seq[string]
          for arg in call.arguments: rendered.add renderExpr(arg)
          return "return eidoCpsWaitSocket(raw, " & rendered.join(", ") & ", " & destination & ")"
        if name == "waitChange":
          return "return eidoCpsWaitChange(raw, " & renderExpr(call.arguments[0]) & ", " & renderExpr(call.arguments[1]) & ")"
        let ms = if name == "yield": "int64(0)" else: renderExpr(call.arguments[0])
        return "return eidoCpsPark(raw, " & ms & ", " & destination &
          ", " & (if name == "pause": "false" else: "true") & ")"
      else:
        target = cpsName(k) & "Start"
      if call.kind == mkInstance: args.add renderExpr(call.receiver)
      for arg in call.arguments: args.add renderExpr(arg)
    result = "current = " & target & "(raw, " & destination & ", raw.roots"
    for arg in args: result.add ", " & arg
    result.add ")\nif current == nil: current = raw\nreturn caContinue"

  var entries: seq[tuple[g: ContinuationGraph, opts: CpsEmissionOptions]]
  var keys = toSeq(needed.items)
  keys.sort(proc(a,b: CallableKey): int =
    result = cmp(ord(a.kind), ord(b.kind))
    if result == 0: result = cmp(a.id,b.id))
  for k in keys:
    var g: ContinuationGraph
    var opts = CpsEmissionOptions(name: cpsName(k), launch: launch,
      syncRoots: (if addressRoots: "" else: "eidoCpsSync"), managedIdentityOnly: true,
      addressRootEnter: (if addressRoots: bindings.bindingAddressEnter else: ""),
      rootLeave: bindings.bindingLeave)
    if k.kind == ckFunction:
      let fn = functions[k]
      if fn.isNative: raise newException(ValueError, "unregistered native CPS seed")
      g = lowerContinuation(fn, summary)
      opts.resultType = fn.result
      for p in fn.parameters: opts.parameters.add p.localId.value
    else:
      let meth = methods[k]
      if meth.isNative: raise newException(ValueError, "unregistered native CPS method")
      let hasInvariant = meth.kind == mkInstance and meth.ownerType.className in invariantOwners
      g = lowerContinuation(meth, summary, hasInvariant)
      opts.resultType = meth.result
      opts.statementContext = NormalExitContext(ownerClassName: meth.ownerType.className,
        runtimeBindings: bindings, instrumentationEnabled: true, suppressBoundary: true)
      if meth.kind == mkInstance: opts.parameters.add meth.receiverLocalId.value
      for p in meth.parameters: opts.parameters.add p.localId.value
      if hasInvariant:
        opts.statementContext.invariantOwner = meth.ownerType.className
        opts.statementContext.invariantReceiver = localName(meth.receiverLocalId, "receiver")
        opts.invariantCheck = renderInvariantValidation(opts.statementContext, 0)
        opts.entryInvariant = opts.invariantCheck
    result.add entrySignature(opts.name, g, opts)
    entries.add (g, opts)

  # Upcasts preserve the original interface thunk, so match all descendant
  # thunk variants for the same concrete implementation.
  for intf in program.interfaces:
    for contract in intf.methods:
      let d: InterfaceCallKey = (intf.sourceName, contract.sourceName)
      if d notin dynamic: continue
      result.add "proc " & cpsDispatch(d.owner, d.name) &
        "(parent: ptr CpsFrame, destination: " & destinationType(contract.result) &
        ", roots: CpsRootHook, source: " & interfaceName(d.owner)
      for i, typ in contract.parameterTypes:
        result.add ", arg" & $i & ": " & renderType(typ)
      result.add "): ptr CpsFrame =\n"
      result.add "  let payload = eidoMemoryPayloadAt(" & interfacePayloadName(d.owner) & ", source)\n"
      let field = "payload[]." & interfaceMethodFieldName(d.owner, d.name)
      for key in graph.implementations.getOrDefault(d):
        if key notin needed: continue
        let meth = methods[key]
        var matches: seq[string]
        for candidate in program.interfaces:
          let other = (candidate.sourceName, d.name)
          if key in graph.implementations.getOrDefault(other):
            # Only same-signature methods of this class can be the original
            # thunk; their pointer type is identical by interface conformance.
            matches.add field & " == " & interfaceThunkName(meth.ownerType.className, candidate.sourceName, d.name)
        if matches.len == 0: continue
        result.add "  if " & matches.join(" or ") & ":\n"
        result.add "    return " & cpsName(key) & "Start(parent, destination, roots, payload[].eido_receiver"
        for i in 0..<contract.parameterTypes.len: result.add ", arg" & $i
        result.add ")\n"
      # Direct implementation: execute once, deliver typed result, return nil.
      var call = interfaceDispatchName(d.owner, d.name) & "(source"
      for i in 0..<contract.parameterTypes.len: call.add ", arg" & $i
      call.add ")"
      if contract.result.kind == frSingle:
        result.add "  if destination == nil: discard " & call & "\n"
        result.add "  else: destination[] = " & call & "\n"
      else: result.add "  " & call & "\n"
      result.add "  return nil\n\n"
  for entry in entries: result.add emitContinuation(entry.g, entry.opts) & "\n"

  for owner in program.classes:
    if not owner.sourceName.startsWith(runnerPrefix): continue
    let bodyInterface = taskPrefix & owner.sourceName[runnerPrefix.len..^1]
    let resultOwner = "eido.stdlib.concurrency.TaskResults<" & owner.sourceName[runnerPrefix.len..^1]
    var failure, cancelled, outcomeType: string
    for candidate in program.classes:
      if candidate.sourceName == resultOwner:
        for meth in candidate.methods:
          if meth.sourceName == "failed": failure = methodName(meth.methodId, resultOwner, meth.sourceName)
          if meth.sourceName == "cancelled": cancelled = methodName(meth.methodId, resultOwner, meth.sourceName)
          if meth.sourceName == "failed": outcomeType = renderType(meth.result.typ)
    if failure.len == 0 or cancelled.len == 0:
      raise newException(ValueError, "missing typed task result factory")
    result.add "proc " & nativeMethodName(owner.sourceName, "runDirect") &
      "(body: " & interfaceName(bodyInterface) & "): " & outcomeType & " =\n" &
      "  try: return " & interfaceDispatchName(bodyInterface, "run") & "(body)\n" &
      "  except EidoFlowFault as fault:\n" &
      "    if fault.status == -2: return " & cancelled & "()\n" &
      "    return " & failure & "(fault.errorCode)\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "faultStatus") &
      "(handle: int64): int64 = eidoTaskRunnerAt(handle).faultStatus\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "faultCode") &
      "(handle: int64): int64 = eidoTaskRunnerAt(handle).faultCode\n"
    let can = nativeMethodName(owner.sourceName, "canSuspend")
    result.add "proc " & can & "(body: " & interfaceName(bodyInterface) & "): bool =\n"
    let entry: InterfaceCallKey = (bodyInterface, "run")
    let field = "payload[]." & interfaceMethodFieldName(bodyInterface, "run")
    var matches: seq[string]
    for key in graph.implementations.getOrDefault(entry):
      if not summary.maySuspend(key): continue
      let meth = methods[key]
      for candidate in program.interfaces:
        let other: InterfaceCallKey = (candidate.sourceName, "run")
        if key in graph.implementations.getOrDefault(other):
          matches.add field & " == " & interfaceThunkName(meth.ownerType.className, candidate.sourceName, "run")
    if matches.len == 0: result.add "  false\n"
    else:
      result.add "  let payload = eidoMemoryPayloadAt(" & interfacePayloadName(bodyInterface) & ", body)\n"
      result.add "  " & matches.join(" or ") & "\n"
    let n = nativeMethodName(owner.sourceName, "begin")
    result.add "proc " & n & "(body: " & interfaceName(bodyInterface) & "): int64 =\n"
    result.add "  inc eidoWorldUnsafeDepth\n  defer: dec eidoWorldUnsafeDepth\n"
    result.add "  let runner = allocateCpsFrame[EidoTaskRunner]()\n"
    if addressRoots:
      result.add "  runner.valueRoot = " & bindings.bindingAddressEnter & "(int64(cast[uint](addr runner.value)))\n"
    else:
      result.add "  eidoCpsRoots(addr runner.base, addr runner.value, -1, true)\n"
    result.add "  let previousArena = activeCpsArena\n  activeCpsArena = addr runner.arena\n  defer: activeCpsArena = previousArena\n"
    result.add "  runner.current = " & cpsDispatch(bodyInterface, "run") &
      "(nil, addr runner.value, " & (if addressRoots: "nil" else: "eidoCpsRoots") & ", body)\n"
    result.add "  if runner.current != nil: runner.current.wait = addr runner.wait\n"
    if not addressRoots: result.add "  eidoCpsSync(addr runner.base)\n"
    result.add "  return int64(cast[uint](runner))\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "step") &
      "(handle: int64): bool = eidoTaskRunnerStep(handle)\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "wakeAt") &
      "(handle: int64): int64 = eidoTaskRunnerAt(handle).wait.wakeAt\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "ready") &
      "(handle: int64): bool =\n" &
      "  let frame = eidoTaskRunnerAt(handle).current\n" &
      "  if frame != nil and frame.wait[].nativeJob != 0: return eidoIoJobDone(frame.wait[].nativeJob)\n" &
      "  frame == nil or (frame.wait[].socketPending and frame.wait[].socketReady) or (frame.wait[].changePending and frame.wait[].observedGeneration != eido_native_method_NativeScheduler_generation()) or frame.wait[].wakeAt <= eido_native_method_NativeSync_monotonicTicks() div 1000000\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "pollIo") &
      "(handle: int64): bool =\n" &
      "  let frame = eidoTaskRunnerAt(handle).current\n" &
      "  if frame == nil or not frame.wait[].socketPending: return false\n" &
      "  if not frame.wait[].socketReady: frame.wait[].socketReady = eidoSocketReadyNow(frame.wait[].socketDescriptor, frame.wait[].socketWriting)\n" &
      "  return true\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "takeJob") &
      "(handle: int64): int64 =\n" &
      "  let frame = eidoTaskRunnerAt(handle).current\n" &
      "  if frame == nil or frame.wait[].nativeJob == 0 or frame.wait[].jobSubmitted: return 0\n" &
      "  frame.wait[].jobSubmitted = true\n  return frame.wait[].nativeJob\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "hasJob") &
      "(handle: int64): bool =\n" &
      "  let frame = eidoTaskRunnerAt(handle).current\n" &
      "  frame != nil and frame.wait[].nativeJob != 0\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "rejectJob") &
      "(job: int64) = eidoIoJobReject(job)\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "outcome") &
      "(handle: int64): int64 = eidoTaskRunnerAt(handle).value\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "release") &
      "(handle: int64) = eidoTaskRunnerRelease(handle)\n"
