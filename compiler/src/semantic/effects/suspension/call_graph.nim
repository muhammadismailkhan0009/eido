## Walks resolved HIR for suspension analysis, independent of scheduling and
## backend representation. Function and method ID domains are distinct.
import std/[sets, tables]
import ../../../hir/[declarations, expressions, program, statements]
import ../../../types/[model, method_kind]
import ../../symbols/ids

type
  CallableKind* = enum
    ckFunction, ckMethod

  CallableKey* = tuple[kind: CallableKind, id: int]

  InterfaceCallKey* = tuple[owner, name: string]

  CallFacts* = object
    callees*: HashSet[CallableKey]
    dynamicCalls*: HashSet[InterfaceCallKey]

  CallGraph* = object
    facts*: Table[CallableKey, CallFacts]
    implementations*: Table[InterfaceCallKey, seq[CallableKey]]

## functionKey participates in call graph processing.
proc functionKey*(id: FunctionId): CallableKey = (ckFunction, id.value)
## methodKey participates in call graph processing.
proc methodKey*(id: MethodId): CallableKey = (ckMethod, id.value)

## scanExpr participates in call graph processing.
proc scanExpr(facts: var CallFacts, expr: HirExpr)

## scanCall participates in call graph processing.
proc scanCall(facts: var CallFacts, call: HirCall) =
  facts.callees.incl functionKey(call.functionId)
  for argument in call.arguments: facts.scanExpr(argument)

## scanMethod participates in call graph processing.
proc scanMethod(facts: var CallFacts, call: HirMethodCall) =
  if call.dispatchKind == hmdInterface:
    facts.dynamicCalls.incl (call.ownerType.interfaceName, call.methodName)
  else:
    facts.callees.incl methodKey(call.methodId)
  if call.kind == mkInstance: facts.scanExpr(call.receiver)
  for argument in call.arguments: facts.scanExpr(argument)

## scanExpr participates in call graph processing.
proc scanExpr(facts: var CallFacts, expr: HirExpr) =
  if expr.isNil: return
  case expr.kind
  of hekCall: facts.scanCall(expr.call)
  of hekMethodCall: facts.scanMethod(expr.methodCall)
  of hekConstruct:
    for field in expr.fields: facts.scanExpr(field.value)
  of hekClassRelation: facts.scanExpr(expr.relatedValue)
  of hekInterfaceConvert: facts.scanExpr(expr.interfaceValue)
  of hekFieldAccess: facts.scanExpr(expr.target)
  of hekOptionalSome, hekOptionalGet: facts.scanExpr(expr.optionalValue)
  of hekUnary: facts.scanExpr(expr.operand)
  of hekBinary:
    facts.scanExpr(expr.left)
    facts.scanExpr(expr.right)
  of hekFunctionReference, hekInteger, hekFloating, hekBoolean, hekChar, hekString, hekNone,
     hekLocal, hekClassFieldAccess: discard

## scanStmt participates in call graph processing.
proc scanStmt(facts: var CallFacts, stmt: HirStmt) =
  if stmt.isNil: return
  case stmt.kind
  of hskVar: facts.scanExpr(stmt.initializer)
  of hskAssign: facts.scanExpr(stmt.assignedValue)
  of hskFieldSet: facts.scanExpr(stmt.fieldValue)
  of hskClassFieldSet: facts.scanExpr(stmt.classFieldValue)
  of hskCall: facts.scanCall(stmt.call)
  of hskMethodCall: facts.scanMethod(stmt.methodCall)
  of hskReturn: facts.scanExpr(stmt.value)
  of hskIf:
    facts.scanExpr(stmt.condition)
    for child in stmt.thenBranch: facts.scanStmt(child)
    for child in stmt.elseBranch: facts.scanStmt(child)
  of hskExists:
    facts.scanExpr(stmt.existsValue)
    for child in stmt.existsBody: facts.scanStmt(child)
  of hskWhile:
    facts.scanExpr(stmt.whileCondition)
    for child in stmt.body: facts.scanStmt(child)
  of hskFor:
    facts.scanStmt(stmt.forInitializer)
    facts.scanExpr(stmt.forCondition)
    facts.scanStmt(stmt.forUpdate)
    for child in stmt.forBody: facts.scanStmt(child)
  of hskBreak, hskContinue, hskTrap: discard

## collectFacts participates in call graph processing.
proc collectFacts(body: seq[HirStmt], requires, ensures: seq[HirExpr]): CallFacts =
  for stmt in body: result.scanStmt(stmt)
  for clause in requires: result.scanExpr(clause)
  for clause in ensures: result.scanExpr(clause)

## includeAncestors participates in call graph processing.
proc includeAncestors(known: Table[string, HirInterface],
                      names: var HashSet[string], name: string) =
  if name in names: return
  names.incl name
  if name in known:
    for parent in known[name].extends:
      includeAncestors(known, names, parent)

## buildCallGraph participates in call graph processing.
proc buildCallGraph*(program: HirProgram): CallGraph =
  var known = initTable[string, HirInterface]()
  for contract in program.interfaces:
    known[contract.sourceName] = contract
  for fn in program.functions:
    result.facts[functionKey(fn.functionId)] =
      collectFacts(fn.body, fn.requires, fn.ensures)
  for decl in program.classes:
    var implemented: HashSet[string]
    for contract in decl.implements:
      includeAncestors(known, implemented, contract)
    for meth in decl.methods:
      let key = methodKey(meth.methodId)
      var facts = collectFacts(meth.body, meth.requires, meth.ensures)
      for clause in meth.inheritedRequires: facts.scanExpr(clause.expr)
      for clause in meth.inheritedEnsures: facts.scanExpr(clause.expr)
      result.facts[key] = facts
      if meth.kind == mkInstance:
        for name in implemented:
          if name notin known: continue
          for contract in known[name].methods:
            if contract.sourceName == meth.sourceName:
              result.implementations.mgetOrPut((name, meth.sourceName), @[]).add key
