## Computes frame requirements from normalized continuation CFG.
## The resume result is defined by the call-completion edge, not live before
## suspension. Arguments/receivers are tracked separately for publication.
import std/[sets, tables]
import ../[expressions, statements]
import ../../semantic/symbols/ids
import ../../types/method_kind
import model

type
  BlockLiveness* = object
    liveIn*, liveOut*: HashSet[int]
    liveAcross*: HashSet[int]
    publicationSlots*: HashSet[int]

  ContinuationLiveness* = object
    blocks*: seq[BlockLiveness]
    frameSlots*: HashSet[int]

  BlockFacts = object
    uses, defs, callUses: HashSet[int]

## use participates in liveness processing.
proc use(f: var BlockFacts, id: int) =
  if id notin f.defs: f.uses.incl id

## scan participates in liveness processing.
proc scan(f: var BlockFacts, expr: HirExpr)

## scan participates in liveness processing.
proc scan(f: var BlockFacts, call: HirCall) =
  for argument in call.arguments: f.scan(argument)

## scan participates in liveness processing.
proc scan(f: var BlockFacts, call: HirMethodCall) =
  if call.kind == mkInstance: f.scan(call.receiver)
  for argument in call.arguments: f.scan(argument)

## scan participates in liveness processing.
proc scan(f: var BlockFacts, expr: HirExpr) =
  if expr.isNil: return
  case expr.kind
  of hekLocal: f.use(expr.localId.value)
  of hekCall: f.scan(expr.call)
  of hekMethodCall: f.scan(expr.methodCall)
  of hekConstruct:
    for field in expr.fields: f.scan(field.value)
  of hekClassRelation: f.scan(expr.relatedValue)
  of hekInterfaceConvert: f.scan(expr.interfaceValue)
  of hekFieldAccess: f.scan(expr.target)
  of hekOptionalSome, hekOptionalGet: f.scan(expr.optionalValue)
  of hekUnary: f.scan(expr.operand)
  of hekBinary:
    f.scan(expr.left)
    f.scan(expr.right)
  else: discard

## scan participates in liveness processing.
proc scan(f: var BlockFacts, stmt: HirStmt) =
  case stmt.kind
  of hskVar:
    f.scan(stmt.initializer)
    f.defs.incl stmt.localId.value
  of hskAssign:
    f.scan(stmt.assignedValue)
    f.defs.incl stmt.targetId.value
  of hskFieldSet:
    f.use(stmt.receiverId.value)
    f.scan(stmt.fieldValue)
  of hskClassFieldSet: f.scan(stmt.classFieldValue)
  of hskCall: f.scan(stmt.call)
  of hskMethodCall: f.scan(stmt.methodCall)
  else: raise newException(ValueError, "nonlinear statement in continuation block")

## facts participates in liveness processing.
proc facts(graph: ContinuationGraph, node: ContinuationBlock): BlockFacts =
  for stmt in node.instructions: result.scan(stmt)
  for id in node.lexicalExits: result.defs.incl id
  let term = node.terminal
  case term.kind
  of ctBranch, ctPresence, ctReturn: result.scan(term.value)
  of ctSuspendCall, ctSuspendMethod:
    var callFacts: BlockFacts
    if term.kind == ctSuspendCall: callFacts.scan(term.call)
    else: callFacts.scan(term.methodCall)
    result.callUses = callFacts.uses
    for id in callFacts.uses: result.use(id)
    if term.resultSlot >= 0: result.defs.incl term.resultSlot
  else: discard
  if term.kind == ctReturn:
    # Normal exit has to observe the original contract inputs and receiver.
    # The result itself is bound only after evaluation of the return expression.
    var contract: BlockFacts
    for clause in graph.ensures: contract.scan(clause)
    contract.uses.excl graph.ensureResultSlot
    if graph.invariantReceiverSlot >= 0:
      contract.uses.incl graph.invariantReceiverSlot
    for id in contract.uses: result.use(id)

## computeLiveness participates in liveness processing.
proc computeLiveness*(graph: ContinuationGraph): ContinuationLiveness =
  var allFacts: seq[BlockFacts]
  for node in graph.blocks:
    allFacts.add facts(graph, node)
    result.blocks.add BlockLiveness()
  var changed = true
  while changed:
    changed = false
    for index in countdown(graph.blocks.high, 0):
      var outgoing: HashSet[int]
      for successor in graph.blocks[index].terminal.successors:
        if successor < 0 or successor >= graph.blocks.len:
          raise newException(ValueError, "invalid continuation successor")
        outgoing = outgoing + result.blocks[successor].liveIn
      let incoming = allFacts[index].uses + (outgoing - allFacts[index].defs)
      if incoming != result.blocks[index].liveIn or
          outgoing != result.blocks[index].liveOut:
        result.blocks[index].liveIn = incoming
        result.blocks[index].liveOut = outgoing
        changed = true
  for index, node in graph.blocks:
    let term = node.terminal
    if term.kind in {ctSuspendCall, ctSuspendMethod}:
      var across = result.blocks[index].liveOut
      across.excl term.resultSlot
      result.blocks[index].liveAcross = across
      result.blocks[index].publicationSlots = allFacts[index].callUses
      result.frameSlots = result.frameSlots + across
      # The resume ABI needs a typed result destination even if it is dead
      # after the call. Argument publication can use these slots or a callee frame.
      if term.resultSlot >= 0: result.frameSlots.incl term.resultSlot
  for id in result.frameSlots:
    if id notin graph.slots:
      raise newException(ValueError, "unknown live continuation slot " & $id)

type
  InstructionLiveness* = object
    liveBefore*, liveAfter*: HashSet[int]
    uses*, definitions*: HashSet[int]
  BlockInstructionLiveness* = object
    instructions*: seq[InstructionLiveness]
    beforeTerminal*: HashSet[int]
  InstructionLivenessReport* = object
    blocks*: seq[BlockInstructionLiveness]
    entryContractUses*: HashSet[int]

## Reports syntactic binding liveness at instruction boundaries using the
## same normalized control flow and transfer functions as continuation frames.
## It does not imply that an object is unreachable when its binding is dead.
proc computeInstructionLiveness*(graph: ContinuationGraph,
    live: ContinuationLiveness): InstructionLivenessReport =
  var preconditions: BlockFacts
  for clause in graph.requires: preconditions.scan(clause)
  if graph.invariantReceiverSlot >= 0:
    preconditions.uses.incl graph.invariantReceiverSlot
  result.entryContractUses = preconditions.uses
  for index, node in graph.blocks:
    let tail = facts(graph, ContinuationBlock(
      lexicalExits: node.lexicalExits, terminal: node.terminal))
    var next = tail.uses + (live.blocks[index].liveOut - tail.defs)
    var report = BlockInstructionLiveness(beforeTerminal: next)
    report.instructions.setLen(node.instructions.len)
    for i in countdown(node.instructions.high, 0):
      var instruction: BlockFacts
      instruction.scan(node.instructions[i])
      let before = instruction.uses + (next - instruction.defs)
      report.instructions[i] = InstructionLiveness(liveBefore: before,
        liveAfter: next, uses: instruction.uses, definitions: instruction.defs)
      next = before
    result.blocks.add report
