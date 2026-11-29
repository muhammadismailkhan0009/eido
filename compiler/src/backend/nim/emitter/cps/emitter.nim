## Executable continuation source emission. The caller supplies call-launch code;
## it must publish roots before a child/park and deliver a typed result before resume.
import std/[algorithm, strutils, tables, sets]
import ../../../../hir/continuations/[model, liveness]
import ../../../../hir/[expressions, statements]
import ../../../../semantic/symbols/ids
import ../../../../types/[function_result, model]
import ../[expression_emitter, names, type_emitter, statement_emitter, normal_exit, contract_emitter]

type
  CpsLaunchEmitter* = proc(term: ContinuationTerm, destination: string): string {.closure.}
  CpsEmissionOptions* = object
    name*: string
    resultType*: FunctionResult
    ## Ordered parameter/receiver slot IDs. Other slots start zero-initialized.
    parameters*: seq[int]
    launch*: CpsLaunchEmitter
    ## Mandatory source statement at normal return if invariantReceiverSlot >= 0.
    invariantCheck*: string
    statementContext*: NormalExitContext
    ## Runs before typed payload reset; must not raise.
    cleanup*: string
    entryInvariant*: string
    syncRoots*: string
    managedIdentityOnly*: bool
    addressRootEnter*, rootLeave*: string

## needsRoot participates in emitter processing.
proc needsRoot(typ: EidoType): bool =
  typ.isIdentityNominalType or typ.kind == etkString

## emitContinuation participates in emitter processing.
proc emitContinuation*(graph: ContinuationGraph, options: CpsEmissionOptions): string =
  ## Output assumes runtime.nim and ordinary generated expression helpers imported.
  ## Exports <name>Frame and <name>Start(parent, destination, roots, args...).
  ## Slots have stable addresses for the frame lifetime; root values are
  ## cleared when lexical scopes exit or synthetic operands become dead.
  let liveness = computeLiveness(graph)
  if options.name.len == 0: raise newException(ValueError, "missing CPS name")
  if graph.entry < 0 or graph.entry >= graph.blocks.len:
    raise newException(ValueError, "invalid CPS entry")
  if graph.invariantReceiverSlot >= 0 and options.invariantCheck.len == 0:
    raise newException(ValueError, "CPS invariant check required")
  let n = options.name
  var ids: seq[int]
  var rooted: seq[int]
  proc needsBinding(typ: EidoType): bool =
    typ.isIdentityNominalType or (not options.managedIdentityOnly and typ.kind == etkString)
  for id in graph.slots.keys: ids.add id
  ids.sort()
  for id in ids:
    if needsBinding(graph.slots[id].typ): rooted.add id
  let addressRoots = options.addressRootEnter.len > 0
  let rootCount = rooted.len + (if options.resultType.kind == frSingle and needsBinding(options.resultType.typ): 1 else: 0)
  proc slot(id: int): string = "f.s" & $id
  proc lines(code: string, indent: int): string =
    for line in code.splitLines:
      if line.len > 0: result.add repeat(' ', indent) & line & "\n"
  result.add "type " & n & "Frame* = object\n  base*: CpsFrame\n"
  for id in ids:
    result.add "  s" & $id & "*: " & renderType(graph.slots[id].typ) & "\n"
  if options.resultType.kind == frSingle:
    result.add "  returned: " & renderType(options.resultType.typ) & "\n"
  if addressRoots and rootCount > 0:
    result.add "  rootTokens: array[" & $rootCount & ", int64]\n"
  result.add "\nproc " & n & "Cleanup(raw: ptr CpsFrame) {.nimcall, raises: [].} =\n"
  result.add "  let f = cast[ptr " & n & "Frame](raw)\n"
  result.add lines(options.cleanup, 2)
  if addressRoots:
    for index in 0..<rootCount:
      result.add "  {.cast(raises: []).}: " & options.rootLeave & "(f.rootTokens[" & $index & "])\n"
  else:
    for id in rooted:
      result.add "  f.base.roots(raw, addr " & slot(id) & ", " & $id & ", false)\n"
    if options.resultType.kind == frSingle and needsBinding(options.resultType.typ):
      result.add "  f.base.roots(raw, addr f.returned, -1, false)\n"
  result.add "  reset(f[])\n\n"
  result.add "proc " & n & "Step(raw: ptr CpsFrame, current: var ptr CpsFrame): CpsAction {.nimcall.} =\n"
  result.add "  let f = cast[ptr " & n & "Frame](raw)\n"
  for id in ids:
    result.add "  template " & localName(LocalId(id), graph.slots[id].sourceName) &
      ": untyped = " & slot(id) & "\n"
  if graph.ensureResultSlot >= 0 and options.resultType.kind == frSingle:
    # Contract result is not necessarily an ordinary graph slot.
    if graph.ensureResultSlot notin graph.slots:
      result.add "  template " & localName(LocalId(graph.ensureResultSlot), "result") &
        ": untyped = f.returned\n"
  result.add "  case f.base.pc\n  of -1:\n"
  result.add lines(options.entryInvariant, 4)
  for clause in graph.requires:
    result.add renderContractCheck(clause, "CPS precondition failed", 4)
  result.add "    f.base.pc = " & $graph.entry & "\n    return caContinue\n"
  for index, node in graph.blocks:
    result.add "  of " & $index & ":\n"
    if options.managedIdentityOnly:
      for id in rooted:
        if graph.slots[id].synthetic and id notin liveness.blocks[index].liveIn:
          result.add "    " & slot(id) & " = 0\n"
    for stmt in node.instructions:
      case stmt.kind
      of hskVar:
        result.add "    " & slot(stmt.localId.value) & " = " & renderExpr(stmt.initializer) & "\n"
      of hskAssign:
        result.add "    " & slot(stmt.targetId.value) & " = " & renderExpr(stmt.assignedValue) & "\n"
      of hskCall, hskMethodCall, hskClassFieldSet:
        result.add lines(renderStmtAt(stmt, 0, options.statementContext), 4)
      of hskFieldSet:
        if options.statementContext.ownerClassName.len == 0:
          raise newException(ValueError, "CPS field mutation requires owner context")
        result.add lines(renderStmtAt(stmt, 0, options.statementContext), 4)
      else: raise newException(ValueError, "nonlinear CPS instruction")
    if options.managedIdentityOnly:
      for id in node.lexicalExits:
        if id in rooted:
          result.add "    " & slot(id) & " = 0\n"
    let term = node.terminal
    case term.kind
    of ctJump:
      result.add "    f.base.pc = " & $term.target & "\n    return caContinue\n"
    of ctBranch, ctPresence:
      var condition = renderExpr(term.value)
      if term.kind == ctPresence:
        condition = (if term.value.typ.isIdentityNominalType: "eidoMemoryPresent(" else: "isSome(") & condition & ")"
      result.add "    f.base.pc = (if " & condition & ": " & $term.target & " else: " & $term.alternate & ")\n    return caContinue\n"
    of ctSuspendCall, ctSuspendMethod:
      if options.launch == nil: raise newException(ValueError, "missing CPS call launcher")
      let destination = if term.resultSlot < 0: "nil" else: "addr " & slot(term.resultSlot)
      result.add "    f.base.pc = " & $term.target & "\n"
      result.add lines(options.launch(term, destination), 4)
    of ctReturn:
      if not term.value.isNil:
        result.add "    f.returned = " & renderExpr(term.value) & "\n"
        if graph.ensureResultSlot in graph.slots:
          result.add "    " & slot(graph.ensureResultSlot) & " = f.returned\n"
      for clause in graph.ensures:
        result.add renderContractCheck(clause, "CPS postcondition failed", 4)
      if options.invariantCheck.len > 0: result.add lines(options.invariantCheck, 4)
      if options.resultType.kind == frSingle:
        result.add "    if f.base.destination != nil:\n      cast[ptr " & renderType(options.resultType.typ) & "](f.base.destination)[] = f.returned\n"
      result.add "    return caReturn\n"
    of ctUnreachable:
      result.add "    raise newException(AssertionDefect, \"unreachable CPS block\")\n"
  result.add "  else: raise newException(AssertionDefect, \"invalid CPS state\")\n\n"
  let destinationType = if options.resultType.kind == frSingle:
    "ptr " & renderType(options.resultType.typ) else: "pointer"
  result.add "proc " & n & "Start*(parent: ptr CpsFrame, destination: " & destinationType & ", roots: CpsRootHook"
  for id in options.parameters:
    if id notin graph.slots: raise newException(ValueError, "unknown CPS parameter")
    result.add ", p" & $id & ": " & renderType(graph.slots[id].typ)
  result.add "): ptr CpsFrame =\n"
  if not addressRoots and rootCount > 0:
    result.add "  doAssert roots != nil, \"identity CPS frame requires root hook\"\n"
  result.add "  let f = allocateCpsFrame[" & n & "Frame](if parent == nil: activeCpsArena else: parent.arena)\n"
  result.add "  if parent != nil: f.base.wait = parent.wait\n"
  result.add "  f.base.parent = parent\n  f.base.destination = destination\n  f.base.roots = roots\n  f.base.pc = -1\n  f.base.step = " & n & "Step\n  f.base.cleanup = " & n & "Cleanup\n"
  result.add "  f.base.layout = " & escape(n) & "\n"
  if options.syncRoots.len > 0: result.add "  f.base.syncRoots = " & options.syncRoots & "\n"
  for id in options.parameters: result.add "  " & slot(id) & " = p" & $id & "\n"
  if addressRoots:
    for index, id in rooted:
      result.add "  f.rootTokens[" & $index & "] = " & options.addressRootEnter &
        "(int64(cast[uint](addr " & slot(id) & ")))\n"
    if rootCount > rooted.len:
      result.add "  f.rootTokens[" & $rooted.len & "] = " & options.addressRootEnter &
        "(int64(cast[uint](addr f.returned)))\n"
  else:
    for id in rooted:
      result.add "  roots(addr f.base, addr " & slot(id) & ", " & $id & ", true)\n"
    if options.resultType.kind == frSingle and needsBinding(options.resultType.typ):
      result.add "  roots(addr f.base, addr f.returned, -1, true)\n"
  result.add "  result = addr f.base\n"
