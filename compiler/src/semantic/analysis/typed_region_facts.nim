## Read-only typed lexical tree for metaprogramming. No backend or domain policy.
import std/tables
import ../../frontend/ast/statements as ast
import ../../hir/[statements, expressions]
import ../../types/[model, method_kind]
import ../../diagnostics/errors
import ../../source/span
import ../symbols/[functions, ids]

type RegionSnapshot = object
  facts: seq[ast.TypedRegionFact]
  bindings: Table[int, int]
  functions: FunctionSymbols
  span: SourceSpan

## Allocate one fact and link it to its parent, with a bounded tree size.
proc addFact(s: var RegionSnapshot, parent: int, kind, role: string,
    typeName = "", callableName = "", binding = 0): int =
  if s.facts.len >= 4095: failAt(s.span, "typed region snapshot budget exceeded")
  result = s.facts.len + 1
  s.facts.add ast.TypedRegionFact(kind: kind, role: role, typeName: typeName,
    callableName: callableName, binding: binding)
  if parent > 0: s.facts[parent - 1].children.add result

## Map checked local identities to opaque equality tokens within this snapshot.
proc bindingToken(s: var RegionSnapshot, id: LocalId): int =
  if id.value notin s.bindings: s.bindings[id.value] = s.bindings.len + 1
  s.bindings[id.value]

## Visit one expression, preserving the checked conversion and call structure.
proc exprFacts(s: var RegionSnapshot, parent: int, role: string, expr: HirExpr, depth: int)

## Visit the evaluated arguments of a checked function call.
proc callFacts(s: var RegionSnapshot, parent: int, call: HirCall, depth: int) =
  s.functions.validateCapture(TypedCaptureUse(call: call))
  for arg in call.arguments: s.exprFacts(parent, "argument", arg, depth + 1)

## Visit the receiver and arguments of a checked method call.
proc methodFacts(s: var RegionSnapshot, parent: int, call: HirMethodCall, depth: int) =
  s.functions.validateCapture(TypedCaptureUse(methodCall: call))
  if call.kind == mkInstance: s.exprFacts(parent, "receiver", call.receiver, depth + 1)
  for arg in call.arguments: s.exprFacts(parent, "argument", arg, depth + 1)

## Snapshot an expression without exposing mutable compiler symbols.
proc exprFacts(s: var RegionSnapshot, parent: int, role: string, expr: HirExpr, depth: int) =
  if expr.isNil: return
  if depth > 256: failAt(s.span, "typed region nesting budget exceeded")
  s.functions.validateCapture(TypedCaptureUse(value: expr))
  let binding = if expr.kind == hekLocal: s.bindingToken(expr.localId) else: 0
  let callable = case expr.kind
    of hekCall: expr.call.functionName
    of hekMethodCall: expr.methodCall.ownerType.displayName & "." & expr.methodCall.methodName
    of hekFunctionReference: expr.referencedFunctionName
    else: ""
  let id = s.addFact(parent, $expr.kind, role, expr.typ.displayName, callable, binding)
  case expr.kind
  of hekOptionalSome, hekOptionalGet: s.exprFacts(id, "value", expr.optionalValue, depth + 1)
  of hekCall: s.callFacts(id, expr.call, depth)
  of hekConstruct:
    for field in expr.fields: s.exprFacts(id, "field:" & field.sourceName, field.value, depth + 1)
  of hekClassRelation: s.exprFacts(id, $expr.classRelationKind, expr.relatedValue, depth + 1)
  of hekInterfaceConvert: s.exprFacts(id, "value", expr.interfaceValue, depth + 1)
  of hekFieldAccess: s.exprFacts(id, "target", expr.target, depth + 1)
  of hekMethodCall: s.methodFacts(id, expr.methodCall, depth)
  of hekUnary: s.exprFacts(id, "operand", expr.operand, depth + 1)
  of hekBinary:
    s.exprFacts(id, "left", expr.left, depth + 1)
    s.exprFacts(id, "right", expr.right, depth + 1)
  else: discard

## Visit one checked statement including nested lexical blocks.
proc stmtFacts(s: var RegionSnapshot, parent: int, role: string, stmt: HirStmt, depth: int)

## Preserve block boundaries in the immutable snapshot.
proc blockFacts(s: var RegionSnapshot, parent: int, role: string, body: seq[HirStmt], depth: int) =
  let id = s.addFact(parent, "block", role)
  for stmt in body: s.stmtFacts(id, "statement", stmt, depth + 1)

## Snapshot checked statements and all expression-bearing positions.
proc stmtFacts(s: var RegionSnapshot, parent: int, role: string, stmt: HirStmt, depth: int) =
  if stmt.isNil: return
  if depth > 256: failAt(s.span, "typed region nesting budget exceeded")
  let binding = case stmt.kind
    of hskVar: s.bindingToken(stmt.localId)
    of hskAssign: s.bindingToken(stmt.targetId)
    of hskFieldSet: s.bindingToken(stmt.receiverId)
    else: 0
  let typ = if stmt.kind == hskVar: stmt.typ.displayName else: ""
  let callable = case stmt.kind
    of hskCall: stmt.call.functionName
    of hskMethodCall: stmt.methodCall.ownerType.displayName & "." & stmt.methodCall.methodName
    else: ""
  let id = s.addFact(parent, $stmt.kind, role, typ, callable, binding)
  case stmt.kind
  of hskVar: s.exprFacts(id, "initializer", stmt.initializer, depth + 1)
  of hskAssign: s.exprFacts(id, "assignedValue", stmt.assignedValue, depth + 1)
  of hskFieldSet: s.exprFacts(id, "fieldValue", stmt.fieldValue, depth + 1)
  of hskClassFieldSet: s.exprFacts(id, "fieldValue", stmt.classFieldValue, depth + 1)
  of hskCall: s.callFacts(id, stmt.call, depth)
  of hskMethodCall: s.methodFacts(id, stmt.methodCall, depth)
  of hskReturn: s.exprFacts(id, "value", stmt.value, depth + 1)
  of hskIf:
    s.exprFacts(id, "condition", stmt.condition, depth + 1)
    s.blockFacts(id, "then", stmt.thenBranch, depth + 1)
    s.blockFacts(id, "else", stmt.elseBranch, depth + 1)
  of hskExists:
    s.exprFacts(id, "value", stmt.existsValue, depth + 1)
    s.blockFacts(id, "body", stmt.existsBody, depth + 1)
  of hskWhile:
    s.exprFacts(id, "condition", stmt.whileCondition, depth + 1)
    s.blockFacts(id, "body", stmt.body, depth + 1)
  of hskFor:
    s.stmtFacts(id, "initializer", stmt.forInitializer, depth + 1)
    s.exprFacts(id, "condition", stmt.forCondition, depth + 1)
    s.stmtFacts(id, "update", stmt.forUpdate, depth + 1)
    s.blockFacts(id, "body", stmt.forBody, depth + 1)
  else: discard

## Build one request-local snapshot for a fully checked lexical block.
proc typedRegionFacts*(body: seq[HirStmt], functions: FunctionSymbols,
    span: SourceSpan): seq[ast.TypedRegionFact] =
  var state = RegionSnapshot(functions: functions, span: span)
  state.blockFacts(0, "root", body, 0)
  state.facts
