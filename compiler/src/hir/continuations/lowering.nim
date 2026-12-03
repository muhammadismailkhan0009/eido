## Splits structured HIR into blocks. A potentially suspending call terminates
## its block; the resume edge defines its result slot. Source evaluation order
## is retained, including short circuiting. No native code is emitted yet.
import std/tables
import ../[declarations, expressions, statements]
import ../../semantic/effects/suspension/inference
import ../../semantic/symbols/ids
import ../../types/[model, method_kind]
import ../../source/span
import model as continuationModel
export continuationModel

type
  Builder = object
    graph: ContinuationGraph
    suspension: SuspensionSummary
    current, nextId: int
    lexicalScopes: seq[seq[int]]

  LoopTargets = object
    breakTarget, continueTarget: int
    scopeDepth: int

## maySuspend participates in lowering processing.
proc maySuspend(summary: SuspensionSummary, call: HirCall): bool =
  summary.maySuspend(call.functionId)

## maySuspend participates in lowering processing.
proc maySuspend(summary: SuspensionSummary, call: HirMethodCall): bool =
  if call.dispatchKind == hmdInterface:
    summary.mayDispatchSuspend(call.ownerType.interfaceName, call.methodName)
  else:
    summary.maySuspend(call.methodId)

## expressionSuspends participates in lowering processing.
proc expressionSuspends(summary: SuspensionSummary, expr: HirExpr): bool

## callSuspends participates in lowering processing.
proc callSuspends(summary: SuspensionSummary, call: HirCall): bool =
  if summary.maySuspend(call): return true
  for argument in call.arguments:
    if summary.expressionSuspends(argument): return true

## callSuspends participates in lowering processing.
proc callSuspends(summary: SuspensionSummary, call: HirMethodCall): bool =
  if summary.maySuspend(call): return true
  if call.kind == mkInstance and summary.expressionSuspends(call.receiver): return true
  for argument in call.arguments:
    if summary.expressionSuspends(argument): return true

## expressionSuspends participates in lowering processing.
proc expressionSuspends(summary: SuspensionSummary, expr: HirExpr): bool =
  if expr.isNil: return false
  case expr.kind
  of hekCall: summary.callSuspends(expr.call)
  of hekMethodCall: summary.callSuspends(expr.methodCall)
  of hekConstruct:
    for field in expr.fields:
      if summary.expressionSuspends(field.value): return true
    false
  of hekClassRelation: summary.expressionSuspends(expr.relatedValue)
  of hekInterfaceConvert: summary.expressionSuspends(expr.interfaceValue)
  of hekFieldAccess: summary.expressionSuspends(expr.target)
  of hekOptionalSome, hekOptionalGet: summary.expressionSuspends(expr.optionalValue)
  of hekUnary: summary.expressionSuspends(expr.operand)
  of hekBinary: summary.expressionSuspends(expr.left) or summary.expressionSuspends(expr.right)
  else: false

## recordSlot participates in lowering processing.
proc recordSlot(b: var Builder, id: int, name: string, typ: EidoType,
                synthetic = false) =
  b.graph.slots[id] = ContinuationSlot(id: id, sourceName: name,
    typ: typ, synthetic: synthetic)
  b.nextId = max(b.nextId, id + 1)

## collectSlots participates in lowering processing.
proc collectSlots(b: var Builder, stmt: HirStmt) =
  if stmt.isNil: return
  case stmt.kind
  of hskVar: b.recordSlot(stmt.localId.value, stmt.sourceName, stmt.typ)
  of hskIf:
    for child in stmt.thenBranch: b.collectSlots(child)
    for child in stmt.elseBranch: b.collectSlots(child)
  of hskExists:
    for child in stmt.existsBody: b.collectSlots(child)
  of hskWhile:
    for child in stmt.body: b.collectSlots(child)
  of hskFor:
    b.collectSlots(stmt.forInitializer)
    b.collectSlots(stmt.forUpdate)
    for child in stmt.forBody: b.collectSlots(child)
  else: discard

## newBlock participates in lowering processing.
proc newBlock(b: var Builder): int =
  result = b.graph.blocks.len
  b.graph.blocks.add ContinuationBlock(terminal:
    ContinuationTerm(kind: ctUnreachable, resultSlot: -1))

## terminate participates in lowering processing.
proc terminate(b: var Builder, term: ContinuationTerm) =
  doAssert b.current >= 0
  b.graph.blocks[b.current].terminal = term
  b.current = -1

## jump participates in lowering processing.
proc jump(b: var Builder, target: int) =
  b.terminate ContinuationTerm(kind: ctJump, target: target, resultSlot: -1)

## append participates in lowering processing.
proc append(b: var Builder, stmt: HirStmt) =
  doAssert b.current >= 0
  b.graph.blocks[b.current].instructions.add stmt

## temp participates in lowering processing.
proc temp(b: var Builder, typ: EidoType, span: SourceSpan): HirExpr =
  let id = b.nextId
  let name = "continuationTemp" & $id
  b.recordSlot(id, name, typ, true)
  HirExpr(kind: hekLocal, typ: typ, span: span, localId: LocalId(id),
    sourceName: name)

## assign participates in lowering processing.
proc assign(b: var Builder, target, value: HirExpr) =
  b.append HirStmt(kind: hskAssign, span: target.span,
    targetId: target.localId, targetName: target.sourceName, assignedValue: value)

## normalize participates in lowering processing.
proc normalize(b: var Builder, expr: HirExpr): HirExpr

## Materialize a child expression before evaluating the next child. This
## explicitly preserves ordering across a later child's suspension.
proc value(b: var Builder, expr: HirExpr): HirExpr =
  let normalized = b.normalize(expr)
  if normalized.kind in {hekLocal, hekInteger, hekFloating, hekBoolean, hekChar, hekNone}:
    return normalized
  result = b.temp(normalized.typ, normalized.span)
  b.append HirStmt(kind: hskVar, span: normalized.span, localId: result.localId,
    sourceName: result.sourceName, typ: normalized.typ, initializer: normalized)

## normalizeCall participates in lowering processing.
proc normalizeCall(b: var Builder, call: HirCall): HirCall =
  new(result)
  result[] = call[]
  result.arguments = @[]
  for argument in call.arguments: result.arguments.add b.value(argument)

## normalizeCall participates in lowering processing.
proc normalizeCall(b: var Builder, call: HirMethodCall): HirMethodCall =
  new(result)
  result[] = call[]
  if call.kind == mkInstance: result.receiver = b.value(call.receiver)
  result.arguments = @[]
  for argument in call.arguments: result.arguments.add b.value(argument)

## suspend participates in lowering processing.
proc suspend(b: var Builder, call: HirCall, resultSlot: int) =
  let resume = b.newBlock()
  b.terminate ContinuationTerm(kind: ctSuspendCall, target: resume,
    call: call, resultSlot: resultSlot)
  b.current = resume

## suspend participates in lowering processing.
proc suspend(b: var Builder, call: HirMethodCall, resultSlot: int) =
  let resume = b.newBlock()
  b.terminate ContinuationTerm(kind: ctSuspendMethod, target: resume,
    methodCall: call, resultSlot: resultSlot)
  b.current = resume

## shortCircuit participates in lowering processing.
proc shortCircuit(b: var Builder, expr: HirExpr): HirExpr =
  let left = b.value(expr.left)
  let rhs = b.newBlock()
  let shortcut = b.newBlock()
  let join = b.newBlock()
  result = b.temp(etBool, expr.span)
  let andOp = expr.op == hboAnd
  b.terminate ContinuationTerm(kind: ctBranch, value: left,
    target: (if andOp: rhs else: shortcut),
    alternate: (if andOp: shortcut else: rhs), resultSlot: -1)
  b.current = shortcut
  b.assign(result, HirExpr(kind: hekBoolean, typ: etBool, span: expr.span,
    boolValue: not andOp))
  b.jump(join)
  b.current = rhs
  let right = b.value(expr.right)
  b.assign(result, right)
  b.jump(join)
  b.current = join

## normalize participates in lowering processing.
proc normalize(b: var Builder, expr: HirExpr): HirExpr =
  if expr.isNil or not b.suspension.expressionSuspends(expr): return expr
  if expr.kind == hekBinary and expr.op in {hboAnd, hboOr}:
    return b.shortCircuit(expr)
  new(result)
  result[] = expr[]
  case expr.kind
  of hekCall:
    result.call = b.normalizeCall(expr.call)
    if b.suspension.maySuspend(result.call):
      let call = result.call
      result = b.temp(expr.typ, expr.span)
      b.suspend(call, result.localId.value)
  of hekMethodCall:
    result.methodCall = b.normalizeCall(expr.methodCall)
    if b.suspension.maySuspend(result.methodCall):
      let call = result.methodCall
      result = b.temp(expr.typ, expr.span)
      b.suspend(call, result.localId.value)
  of hekConstruct:
    result.fields = @[]
    for field in expr.fields:
      var next = field
      next.value = b.value(field.value)
      result.fields.add next
  of hekClassRelation: result.relatedValue = b.value(expr.relatedValue)
  of hekInterfaceConvert: result.interfaceValue = b.value(expr.interfaceValue)
  of hekFieldAccess: result.target = b.value(expr.target)
  of hekOptionalSome, hekOptionalGet: result.optionalValue = b.value(expr.optionalValue)
  of hekUnary: result.operand = b.value(expr.operand)
  of hekBinary:
    result.left = b.value(expr.left)
    result.right = b.value(expr.right)
  else: discard

## lowerStmt participates in lowering processing.
proc lowerStmt(b: var Builder, stmt: HirStmt, loop: LoopTargets)

## clearScopes participates in lowering processing.
proc clearScopes(b: var Builder, depth: int) =
  doAssert b.current >= 0
  for i in depth..<b.lexicalScopes.len:
    b.graph.blocks[b.current].lexicalExits.add b.lexicalScopes[i]

## lowerBody participates in lowering processing.
proc lowerBody(b: var Builder, body: seq[HirStmt], loop: LoopTargets) =
  b.lexicalScopes.add @[]
  for stmt in body:
    if b.current < 0: break
    b.lowerStmt(stmt, loop)
    if stmt.kind == hskVar:
      b.lexicalScopes[^1].add stmt.localId.value
  if b.current >= 0: b.clearScopes(b.lexicalScopes.high)
  discard b.lexicalScopes.pop()

## lowerStmt participates in lowering processing.
proc lowerStmt(b: var Builder, stmt: HirStmt, loop: LoopTargets) =
  if stmt.isNil or b.current < 0: return
  case stmt.kind
  of hskIf, hskExists:
    let presence = stmt.kind == hskExists
    let condition = b.normalize(if presence: stmt.existsValue else: stmt.condition)
    let yes = b.newBlock()
    let no = b.newBlock()
    let join = b.newBlock()
    b.terminate ContinuationTerm(kind: (if presence: ctPresence else: ctBranch),
      value: condition, target: yes, alternate: no, resultSlot: -1)
    b.current = yes
    b.lowerBody((if presence: stmt.existsBody else: stmt.thenBranch), loop)
    let yesFalls = b.current >= 0
    if yesFalls: b.jump(join)
    b.current = no
    if not presence: b.lowerBody(stmt.elseBranch, loop)
    let noFalls = b.current >= 0
    if noFalls: b.jump(join)
    b.current = if yesFalls or noFalls: join else: -1
  of hskWhile, hskFor:
    let forLoop = stmt.kind == hskFor
    if forLoop:
      b.lowerStmt(stmt.forInitializer, loop)
      b.lexicalScopes.add @[]
      if stmt.forInitializer != nil and stmt.forInitializer.kind == hskVar:
        b.lexicalScopes[^1].add stmt.forInitializer.localId.value
    let head = b.newBlock()
    let body = b.newBlock()
    let done = b.newBlock()
    let update = if forLoop: b.newBlock() else: head
    b.jump(head)
    b.current = head
    let condition = b.normalize(if forLoop: stmt.forCondition else: stmt.whileCondition)
    if condition.isNil: b.jump(body)
    else: b.terminate ContinuationTerm(kind: ctBranch, value: condition,
      target: body, alternate: done, resultSlot: -1)
    b.current = body
    let targets = LoopTargets(breakTarget: done, continueTarget: update, scopeDepth: b.lexicalScopes.len)
    b.lowerBody((if forLoop: stmt.forBody else: stmt.body), targets)
    if b.current >= 0: b.jump(update)
    if forLoop:
      b.current = update
      b.lowerStmt(stmt.forUpdate, loop)
      if b.current >= 0: b.jump(head)
    b.current = done
    if forLoop:
      b.clearScopes(b.lexicalScopes.high)
      discard b.lexicalScopes.pop()
  of hskBreak:
    b.clearScopes(loop.scopeDepth)
    b.jump(loop.breakTarget)
  of hskContinue:
    b.clearScopes(loop.scopeDepth)
    b.jump(loop.continueTarget)
  of hskTrap:
    b.terminate ContinuationTerm(kind: ctUnreachable, resultSlot: -1)
  of hskReturn:
    let returned = b.normalize(stmt.value)
    b.terminate ContinuationTerm(kind: ctReturn, value: returned, resultSlot: -1)
  else:
    var next: HirStmt
    new(next)
    next[] = stmt[]
    case stmt.kind
    of hskVar: next.initializer = b.normalize(stmt.initializer)
    of hskAssign: next.assignedValue = b.normalize(stmt.assignedValue)
    of hskFieldSet: next.fieldValue = b.normalize(stmt.fieldValue)
    of hskClassFieldSet: next.classFieldValue = b.normalize(stmt.classFieldValue)
    of hskCall:
      if b.suspension.callSuspends(stmt.call):
        next.call = b.normalizeCall(stmt.call)
        if b.suspension.maySuspend(next.call):
          b.suspend(next.call, -1)
          return
    of hskMethodCall:
      if b.suspension.callSuspends(stmt.methodCall):
        next.methodCall = b.normalizeCall(stmt.methodCall)
        if b.suspension.maySuspend(next.methodCall):
          b.suspend(next.methodCall, -1)
          return
    else: discard
    b.append(next)

## lowerBodyGraph participates in lowering processing.
proc lowerBodyGraph(b: var Builder, body: seq[HirStmt]) =
  for stmt in body: b.collectSlots(stmt)
  b.graph.entry = b.newBlock()
  b.current = b.graph.entry
  b.lowerBody(body, LoopTargets(breakTarget: -1, continueTarget: -1))
  if b.current >= 0:
    b.terminate ContinuationTerm(kind: ctReturn, resultSlot: -1)

## lowerContinuation participates in lowering processing.
proc lowerContinuation*(fn: HirFunction, summary: SuspensionSummary): ContinuationGraph =
  var b = Builder(suspension: summary)
  b.graph.ensureResultSlot = fn.ensureResultLocalId.value
  b.graph.invariantReceiverSlot = -1
  b.graph.requires = fn.requires
  b.graph.ensures = fn.ensures
  for p in fn.parameters: b.recordSlot(p.localId.value, p.sourceName, p.typ)
  b.nextId = max(b.nextId, fn.ensureResultLocalId.value + 1)
  b.lowerBodyGraph(fn.body)
  b.graph

## lowerContinuation participates in lowering processing.
proc lowerContinuation*(meth: HirMethod, summary: SuspensionSummary,
                        enforceInvariant = false): ContinuationGraph =
  var b = Builder(suspension: summary)
  b.graph.ensureResultSlot = meth.ensureResultLocalId.value
  b.graph.invariantReceiverSlot = -1
  if meth.kind == mkInstance:
    b.recordSlot(meth.receiverLocalId.value, "receiver", meth.methodReceiverType)
    if enforceInvariant: b.graph.invariantReceiverSlot = meth.receiverLocalId.value
  for p in meth.parameters: b.recordSlot(p.localId.value, p.sourceName, p.typ)
  for clause in meth.inheritedRequires: b.graph.requires.add clause.expr
  b.graph.requires.add meth.requires
  for clause in meth.inheritedEnsures: b.graph.ensures.add clause.expr
  b.graph.ensures.add meth.ensures
  b.nextId = max(b.nextId, meth.ensureResultLocalId.value + 1)
  b.lowerBodyGraph(meth.body)
  b.graph
