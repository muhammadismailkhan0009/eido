## Conservative, field-sensitive may-effects over resolved, specialized HIR.
## These describe declarations, not receiver identity/alias sets or liveness.
## No optimization or concurrency decision may assume unknown effects are absent.
import std/[sets, tables]
import ../../hir/[declarations, expressions, program, statements]
import ../../types/[model, method_kind]
import ../symbols/ids
import suspension/call_graph
export call_graph.CallableKey, call_graph.functionKey, call_graph.methodKey

type
  FieldEffectKey* = tuple[owner, behaviorName, member: string, classOwned: bool]
  UnknownEffect* = enum
    ueNative, ueInterfaceDispatch, ueDeepCopy, ueMissingField, ueMissingCallee
  BehavioralEffects* = object
    reads*, writes*, initializes*: HashSet[FieldEffectKey]
    identityStores*: HashSet[FieldEffectKey]
    constructions*, copies*: HashSet[string]
    unknown*: set[UnknownEffect]
  BehavioralEffectFacts* = object
    direct*: BehavioralEffects
    callees*: HashSet[CallableKey]
  BehavioralEffectAnalysis* = object
    facts*: Table[CallableKey, BehavioralEffectFacts]
    transitive*: Table[CallableKey, BehavioralEffects]
  FieldDeclaration = object
    key: FieldEffectKey
    typ: EidoType
  EffectContext = object
    fields: Table[tuple[owner, member: string, classOwned: bool], FieldDeclaration]
    invariants: Table[string, seq[HirExpr]]
    graph: CallGraph
  Walker = object
    facts: BehavioralEffectFacts
    owner: string
    receiverId: int
    activeInvariants: HashSet[string]

## Returns the nominal owner name for a class or defined value.
proc nominalName(typ: EidoType): string =
  if typ.kind == etkClass: typ.className
  elif typ.isDefinedValue: typ.valueName
  else: ""

## Records a resolved declaration-level field read, write or initialization.
proc recordField(w: var Walker, ctx: EffectContext, owner, member: string,
    classOwned, writing: bool, initializing = false) =
  let lookup = (owner, member, classOwned)
  if lookup notin ctx.fields:
    w.facts.direct.unknown.incl ueMissingField
    return
  let field = ctx.fields[lookup]
  if initializing:
    w.facts.direct.initializes.incl field.key
  elif writing:
    w.facts.direct.writes.incl field.key
  else:
    w.facts.direct.reads.incl field.key
  if (writing or initializing) and field.typ.kind in {etkClass, etkInterface}:
    # Potential identity publication, NOT proof of retention beyond the call.
    w.facts.direct.identityStores.incl field.key

## Walks a resolved expression and records its possible effects.
proc scanExpr(w: var Walker, ctx: EffectContext, expr: HirExpr)

## Includes invariant effects once per active recursive scan.
proc scanInvariants(w: var Walker, ctx: EffectContext, owner: string) =
  if owner in w.activeInvariants: return
  w.activeInvariants.incl owner
  for clause in ctx.invariants.getOrDefault(owner):
    w.scanExpr(ctx, clause)
  w.activeInvariants.excl owner

## Records a direct function call and scans its argument expressions.
proc scanCall(w: var Walker, ctx: EffectContext, call: HirCall) =
  if call.isNative: w.facts.direct.unknown.incl ueNative
  w.facts.callees.incl functionKey(call.functionId)
  for argument in call.arguments: w.scanExpr(ctx, argument)

## Records resolved method targets, argument effects and uncertain dispatch.
proc scanMethod(w: var Walker, ctx: EffectContext, call: HirMethodCall) =
  if call.dispatchKind == hmdInterface:
    # Include known implementations, but retain an uncertainty marker.
    w.facts.direct.unknown.incl ueInterfaceDispatch
    for target in ctx.graph.implementations.getOrDefault(
        (call.ownerType.interfaceName, call.methodName)):
      w.facts.callees.incl target
  else:
    w.facts.callees.incl methodKey(call.methodId)
  if call.isNative: w.facts.direct.unknown.incl ueNative
  if call.kind == mkInstance: w.scanExpr(ctx, call.receiver)
  for argument in call.arguments: w.scanExpr(ctx, argument)

## Walks a resolved expression and records its possible effects.
proc scanExpr(w: var Walker, ctx: EffectContext, expr: HirExpr) =
  if expr.isNil: return
  case expr.kind
  of hekCall: w.scanCall(ctx, expr.call)
  of hekMethodCall: w.scanMethod(ctx, expr.methodCall)
  of hekConstruct:
    w.facts.direct.constructions.incl expr.constructedTypeName
    for field in expr.fields:
      w.recordField(ctx, expr.constructedTypeName, field.sourceName, false, false, true)
      w.scanExpr(ctx, field.value)
    if expr.checkInvariant: w.scanInvariants(ctx, expr.constructedTypeName)
  of hekClassRelation:
    if expr.classRelationKind == hcvrCopy:
      w.facts.direct.copies.incl nominalName(expr.relatedValue.typ)
      # Deep graph traversal can touch aliased, dynamically reachable objects.
      w.facts.direct.unknown.incl ueDeepCopy
    w.scanExpr(ctx, expr.relatedValue)
  of hekInterfaceConvert: w.scanExpr(ctx, expr.interfaceValue)
  of hekFieldAccess:
    w.recordField(ctx, nominalName(expr.target.typ), expr.sourceFieldName, false, false)
    w.scanExpr(ctx, expr.target)
  of hekClassFieldAccess:
    w.recordField(ctx, nominalName(expr.classFieldOwner), expr.classFieldName, true, false)
  of hekOptionalSome, hekOptionalGet: w.scanExpr(ctx, expr.optionalValue)
  of hekUnary: w.scanExpr(ctx, expr.operand)
  of hekBinary:
    w.scanExpr(ctx, expr.left)
    w.scanExpr(ctx, expr.right)
  of hekFunctionReference, hekInteger, hekFloating, hekBoolean, hekChar,
     hekString, hekNone, hekLocal: discard

## Collects possible declaration effects in one resolved statement.
proc scanStmt(w: var Walker, ctx: EffectContext, stmt: HirStmt) =
  if stmt.isNil: return
  case stmt.kind
  of hskVar: w.scanExpr(ctx, stmt.initializer)
  of hskAssign: w.scanExpr(ctx, stmt.assignedValue)
  of hskFieldSet:
    # The current language permits direct instance field mutation only through
    # the method's own receiver. Do not guess for generated/unrecognized HIR.
    if w.owner.len > 0 and stmt.receiverId.value == w.receiverId:
      w.recordField(ctx, w.owner, stmt.fieldName, false, true)
      w.scanInvariants(ctx, w.owner)
    else:
      w.facts.direct.unknown.incl ueMissingField
    w.scanExpr(ctx, stmt.fieldValue)
  of hskClassFieldSet:
    w.recordField(ctx, nominalName(stmt.classFieldOwner), stmt.classFieldName, true, true)
    w.scanExpr(ctx, stmt.classFieldValue)
  of hskCall: w.scanCall(ctx, stmt.call)
  of hskMethodCall: w.scanMethod(ctx, stmt.methodCall)
  of hskReturn: w.scanExpr(ctx, stmt.value)
  of hskIf:
    w.scanExpr(ctx, stmt.condition)
    for child in stmt.thenBranch: w.scanStmt(ctx, child)
    for child in stmt.elseBranch: w.scanStmt(ctx, child)
  of hskExists:
    w.scanExpr(ctx, stmt.existsValue)
    for child in stmt.existsBody: w.scanStmt(ctx, child)
  of hskWhile:
    w.scanExpr(ctx, stmt.whileCondition)
    for child in stmt.body: w.scanStmt(ctx, child)
  of hskFor:
    w.scanStmt(ctx, stmt.forInitializer)
    w.scanExpr(ctx, stmt.forCondition)
    w.scanStmt(ctx, stmt.forUpdate)
    for child in stmt.forBody: w.scanStmt(ctx, child)
  of hskBreak, hskContinue, hskTrap: discard

## Collects direct effects over a callable body and its contract clauses.
proc scanBody(w: var Walker, ctx: EffectContext, body: seq[HirStmt],
    requires, ensures: seq[HirExpr], isNative: bool) =
  if isNative: w.facts.direct.unknown.incl ueNative
  for stmt in body: w.scanStmt(ctx, stmt)
  for clause in requires: w.scanExpr(ctx, clause)
  for clause in ensures: w.scanExpr(ctx, clause)

## Unions conservative effect sets and reports whether the summary grew.
proc merge(dst: var BehavioralEffects, src: BehavioralEffects): bool =
  template addAll(target, source: untyped) =
    for item in source:
      if item notin target:
        target.incl item
        result = true
  addAll(dst.reads, src.reads)
  addAll(dst.writes, src.writes)
  addAll(dst.initializes, src.initializes)
  addAll(dst.identityStores, src.identityStores)
  addAll(dst.constructions, src.constructions)
  addAll(dst.copies, src.copies)
  if not (src.unknown <= dst.unknown):
    dst.unknown = dst.unknown + src.unknown
    result = true

## Computes transitive declaration effects to a fixed point across resolved call edges.
proc inferBehaviorEffects*(program: HirProgram): BehavioralEffectAnalysis =
  ## All callable effects are monotone may-sets. A reverse-call worklist
  ## propagates changes through recursion and shared callees until convergence.
  var ctx: EffectContext
  ctx.graph = buildCallGraph(program)
  for cls in program.classes:
    ctx.invariants[cls.sourceName] = cls.invariants
    for field in cls.fields:
      let key = (cls.sourceName, field.behaviorName, field.sourceName, false)
      ctx.fields[(cls.sourceName, field.sourceName, false)] =
        FieldDeclaration(key: key, typ: field.typ)
    for field in cls.classFields:
      let key = (cls.sourceName, field.behaviorName, field.sourceName, true)
      ctx.fields[(cls.sourceName, field.sourceName, true)] =
        FieldDeclaration(key: key, typ: field.typ)
  for fn in program.functions:
    var w = Walker(receiverId: -1)
    w.scanBody(ctx, fn.body, fn.requires, fn.ensures, fn.isNative)
    result.facts[functionKey(fn.functionId)] = w.facts
  for cls in program.classes:
    for meth in cls.methods:
      var w = Walker(owner: cls.sourceName, receiverId: -1)
      if meth.kind == mkInstance:
        w.receiverId = meth.receiverLocalId.value
        w.scanInvariants(ctx, cls.sourceName)
      w.scanBody(ctx, meth.body, meth.requires, meth.ensures, meth.isNative)
      for clause in meth.inheritedRequires: w.scanExpr(ctx, clause.expr)
      for clause in meth.inheritedEnsures: w.scanExpr(ctx, clause.expr)
      result.facts[methodKey(meth.methodId)] = w.facts
  var reverse: Table[CallableKey, seq[CallableKey]]
  var queue: seq[CallableKey]
  var pending: HashSet[CallableKey]
  for key, facts in result.facts:
    result.transitive[key] = facts.direct
    for callee in facts.callees:
      if callee notin result.facts:
        result.transitive[key].unknown.incl ueMissingCallee
      else:
        reverse.mgetOrPut(callee, @[]).add key
    queue.add key
    pending.incl key
  var cursor = 0
  while cursor < queue.len:
    let callee = queue[cursor]
    inc cursor
    pending.excl callee
    # Copy the value to avoid mutating a table while borrowing another entry.
    let effects = result.transitive[callee]
    for caller in reverse.getOrDefault(callee):
      if caller != callee and result.transitive[caller].merge(effects):
        if caller notin pending:
          queue.add caller
          pending.incl caller
