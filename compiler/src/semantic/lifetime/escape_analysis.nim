## Flow-insensitive, interprocedural provenance of nominal identities.
## This is an analysis report, not a proof of eligibility for stack allocation.
## A field write is conservatively publication, even on a fresh receiver.
import std/[sets, tables]
import ../../hir/[declarations, expressions, statements, program]
import ../../types/[model, method_kind, function_result, storage]
import ../../source/span
import ../symbols/ids
import ../effects/behavior_effects as effects
import ../effects/suspension/call_graph
export call_graph.CallableKey, call_graph.functionKey, call_graph.methodKey
export effects.FieldEffectKey

type
  EscapeReason* = enum
    erReturned, erStored, erOpaqueCall
  EscapeUncertainty* = enum
    euNative, euDynamicDispatch, euMissingCallee, euSharedCopy
  IdentitySiteKind* = enum
    iskConstruction, iskCopy, iskCallResult
  IdentitySite* = object
    span*: SourceSpan
    typeName*: string
    kind*: IdentitySiteKind
    reasons*: set[EscapeReason]
    storedInto*: HashSet[FieldEffectKey]
  InputEscape* = object
    name*: string
    localId*: int
    tracked*: bool
    reasons*: set[EscapeReason]
    storedInto*: HashSet[FieldEffectKey]
  CallableEscape* = object
    inputs*: seq[InputEscape]
    sites*: seq[IdentitySite]
    uncertainty*: set[EscapeUncertainty]
  EscapeAnalysis* = object
    callables*: Table[CallableKey, CallableEscape]
  Callable = object
    inputs: seq[InputEscape]
    body: seq[HirStmt]
    requires, ensures: seq[HirExpr]
    resultSlot: int
    hasIdentityResult, isNative: bool
    owner: string
    receiverId: int
  Invariant = object
    clauses: seq[HirExpr]
    receiverId: int
  Context = object
    invariants: Table[string, Invariant]
    sharedCopy: HashSet[string]
    fields: Table[tuple[owner, member: string, classOwned: bool], FieldEffectKey]
  Origins = HashSet[int]
  Walker = object
    locals: Table[int, Origins]
    sites: Table[pointer, int]
    report: CallableEscape
    changed: bool
    returned: Origins
    activeInvariants: HashSet[string]
  Override = object
    active: bool
    id: int
    origins: Origins

## Recognizes managed nominal identity values, excluding raw Storage capabilities.
proc isNominalIdentity*(typ: EidoType): bool =
  typ.kind == etkInterface or
    (typ.kind == etkClass and not isConcreteStorageTypeName(typ.className))

## Unions origin sets and reports whether new origins were added.
proc includeAll(dst: var Origins, src: Origins): bool =
  for id in src:
    if id notin dst:
      dst.incl id
      result = true

## Accumulates possible identity origins for a local binding.
proc bindOrigins(w: var Walker, id: int, values: Origins) =
  if w.locals.mgetOrPut(id, initHashSet[int]()).includeAll(values):
    w.changed = true

## Marks the supplied identity origins with a possible escape reason.
proc mark(w: var Walker, values: Origins, reason: EscapeReason) =
  for id in values:
    if id < w.report.inputs.len:
      w.report.inputs[id].reasons.incl reason
    else:
      w.report.sites[id - w.report.inputs.len].reasons.incl reason

## Associates identity origins with possible persistent field publication.
proc markStored(w: var Walker, values: Origins,
    destinations: HashSet[FieldEffectKey]) =
  w.mark(values, erStored)
  for id in values:
    if id < w.report.inputs.len:
      for field in destinations: w.report.inputs[id].storedInto.incl field
    else:
      for field in destinations:
        w.report.sites[id - w.report.inputs.len].storedInto.incl field

## Resolves the destination declaration of a possible identity store.
proc recordStore(w: var Walker, ctx: Context, values: Origins,
    owner, member: string, classOwned: bool) =
  var destinations: HashSet[FieldEffectKey]
  let key = (owner, member, classOwned)
  if key in ctx.fields: destinations.incl ctx.fields[key]
  w.markStored(values, destinations)

## Registers or retrieves the origin for a resolved identity-producing expression.
proc site(w: var Walker, expr: HirExpr, name: string, kind: IdentitySiteKind): int =
  # HIR node identity is used only within this traversal, never serialized.
  let key = cast[pointer](expr)
  if key notin w.sites:
    w.sites[key] = w.report.inputs.len + w.report.sites.len
    w.report.sites.add IdentitySite(span: expr.span, typeName: name, kind: kind)
    w.changed = true
  w.sites[key]

## Propagates conservative identity origins through one resolved expression.
proc evaluate(w: var Walker, ctx: Context, summaries: EscapeAnalysis,
    expr: HirExpr, ov = Override()): Origins

## Visits a receiver invariant with a bounded recursion guard.
proc scanInvariant(w: var Walker, ctx: Context, summaries: EscapeAnalysis,
    owner: string, receiver: Origins) =
  if owner notin ctx.invariants or owner in w.activeInvariants: return
  let inv = ctx.invariants[owner]
  w.activeInvariants.incl owner
  let ov = Override(active: true, id: inv.receiverId, origins: receiver)
  for clause in inv.clauses: discard w.evaluate(ctx, summaries, clause, ov)
  w.activeInvariants.excl owner

## Marks argument origins as potentially escaping through an opaque operation.
proc opaque(w: var Walker, values: seq[Origins], reason: EscapeUncertainty,
    identityResult: bool): Origins =
  w.report.uncertainty.incl reason
  for value in values:
    w.mark(value, erOpaqueCall)
    if identityResult: discard result.includeAll(value)

## Projects a callee escape summary onto the supplied argument origins.
proc applyCall(w: var Walker, summaries: EscapeAnalysis, key: CallableKey,
    values: seq[Origins], identityResult, native, dynamic: bool): Origins =
  if dynamic: return w.opaque(values, euDynamicDispatch, identityResult)
  if native: return w.opaque(values, euNative, identityResult)
  if key notin summaries.callables:
    return w.opaque(values, euMissingCallee, identityResult)
  let target = summaries.callables[key]
  if target.inputs.len != values.len:
    return w.opaque(values, euMissingCallee, identityResult)
  w.report.uncertainty = w.report.uncertainty + target.uncertainty
  for i, input in target.inputs:
    if erStored in input.reasons: w.markStored(values[i], input.storedInto)
    if erOpaqueCall in input.reasons: w.mark(values[i], erOpaqueCall)
    if identityResult and erReturned in input.reasons:
      discard result.includeAll(values[i])

## Evaluates a function call using its resolved target and escape summary.
proc evaluateCall(w: var Walker, ctx: Context, summaries: EscapeAnalysis,
    call: HirCall, ov: Override): Origins =
  var values: seq[Origins]
  for arg in call.arguments: values.add w.evaluate(ctx, summaries, arg, ov)
  w.applyCall(summaries, functionKey(call.functionId), values,
    call.result.kind == frSingle and call.result.typ.isNominalIdentity,
    call.isNative, false)

## Evaluates receiver and argument origins for a method invocation.
proc evaluateMethod(w: var Walker, ctx: Context, summaries: EscapeAnalysis,
    call: HirMethodCall, ov: Override): Origins =
  var values: seq[Origins]
  if call.kind == mkInstance: values.add w.evaluate(ctx, summaries, call.receiver, ov)
  for arg in call.arguments: values.add w.evaluate(ctx, summaries, arg, ov)
  w.applyCall(summaries, methodKey(call.methodId), values,
    call.result.kind == frSingle and call.result.typ.isNominalIdentity,
    call.isNative, call.dispatchKind == hmdInterface)

## Propagates conservative identity origins through one resolved expression.
proc evaluate(w: var Walker, ctx: Context, summaries: EscapeAnalysis,
    expr: HirExpr, ov = Override()): Origins =
  if expr.isNil: return
  case expr.kind
  of hekLocal:
    if ov.active and expr.localId.value == ov.id: result = ov.origins
    else: result = w.locals.getOrDefault(expr.localId.value)
  of hekCall, hekMethodCall:
    if expr.kind == hekCall:
      result = w.evaluateCall(ctx, summaries, expr.call, ov)
    else:
      result = w.evaluateMethod(ctx, summaries, expr.methodCall, ov)
    if expr.typ.isNominalIdentity:
      # This site describes a returned handle, not a local allocation or proof
      # of freshness. Forwarded input origins remain in the set as well.
      let name = if expr.typ.kind == etkClass: expr.typ.className
                 else: expr.typ.interfaceName
      result.incl w.site(expr, name, iskCallResult)
  of hekConstruct:
    if expr.typ.isNominalIdentity:
      result.incl w.site(expr, expr.constructedTypeName, iskConstruction)
    for field in expr.fields:
      let value = w.evaluate(ctx, summaries, field.value, ov)
      # A returned/retained aggregate can keep its constructor inputs alive.
      discard result.includeAll(value)
    if expr.checkInvariant:
      w.scanInvariant(ctx, summaries, expr.constructedTypeName, result)
  of hekClassRelation:
    let source = w.evaluate(ctx, summaries, expr.relatedValue, ov)
    if expr.classRelationKind == hcvrRef:
      result = source
    elif expr.typ.isNominalIdentity:
      result.incl w.site(expr, expr.typ.className, iskCopy)
      if expr.typ.className in ctx.sharedCopy:
        # The backend copies interface handles/Storage descriptors by value;
        # nested sharing must not be mistaken for detached entire reachability.
        discard result.includeAll(source)
        w.report.uncertainty.incl euSharedCopy
  of hekFieldAccess:
    let target = w.evaluate(ctx, summaries, expr.target, ov)
    if expr.typ.isNominalIdentity:
      # Projecting a field conservatively inherits its receiver's provenance.
      result = target
  of hekInterfaceConvert: result = w.evaluate(ctx, summaries, expr.interfaceValue, ov)
  of hekOptionalSome, hekOptionalGet: result = w.evaluate(ctx, summaries, expr.optionalValue, ov)
  of hekUnary: discard w.evaluate(ctx, summaries, expr.operand, ov)
  of hekBinary:
    discard w.evaluate(ctx, summaries, expr.left, ov)
    discard w.evaluate(ctx, summaries, expr.right, ov)
  of hekFunctionReference, hekInteger, hekFloating, hekBoolean, hekChar,
     hekString, hekNone, hekClassFieldAccess: discard
  if not expr.typ.isNominalIdentity: result.clear()

## Propagates possible identity origins through a resolved statement.
proc scanStmt(w: var Walker, ctx: Context, summaries: EscapeAnalysis,
    item: Callable, stmt: HirStmt) =
  if stmt.isNil: return
  case stmt.kind
  of hskVar:
    let value = w.evaluate(ctx, summaries, stmt.initializer)
    w.bindOrigins(stmt.localId.value, value)
  of hskAssign:
    let value = w.evaluate(ctx, summaries, stmt.assignedValue)
    w.bindOrigins(stmt.targetId.value, value)
  of hskFieldSet:
    let value = w.evaluate(ctx, summaries, stmt.fieldValue)
    if stmt.receiverId.value == item.receiverId:
      w.recordStore(ctx, value, item.owner, stmt.fieldName, false)
      w.scanInvariant(ctx, summaries, item.owner, w.locals.getOrDefault(item.receiverId))
    else:
      w.mark(value, erStored)
  of hskClassFieldSet:
    let value = w.evaluate(ctx, summaries, stmt.classFieldValue)
    let owner = if stmt.classFieldOwner.kind == etkClass: stmt.classFieldOwner.className
                elif stmt.classFieldOwner.isDefinedValue: stmt.classFieldOwner.valueName
                else: ""
    w.recordStore(ctx, value, owner, stmt.classFieldName, true)
  of hskCall: discard w.evaluateCall(ctx, summaries, stmt.call, Override())
  of hskMethodCall: discard w.evaluateMethod(ctx, summaries, stmt.methodCall, Override())
  of hskReturn:
    let value = w.evaluate(ctx, summaries, stmt.value)
    w.mark(value, erReturned)
    if w.returned.includeAll(value): w.changed = true
  of hskIf:
    discard w.evaluate(ctx, summaries, stmt.condition)
    for child in stmt.thenBranch: w.scanStmt(ctx, summaries, item, child)
    for child in stmt.elseBranch: w.scanStmt(ctx, summaries, item, child)
  of hskExists:
    discard w.evaluate(ctx, summaries, stmt.existsValue)
    for child in stmt.existsBody: w.scanStmt(ctx, summaries, item, child)
  of hskWhile:
    discard w.evaluate(ctx, summaries, stmt.whileCondition)
    for child in stmt.body: w.scanStmt(ctx, summaries, item, child)
  of hskFor:
    w.scanStmt(ctx, summaries, item, stmt.forInitializer)
    discard w.evaluate(ctx, summaries, stmt.forCondition)
    for child in stmt.forBody: w.scanStmt(ctx, summaries, item, child)
    w.scanStmt(ctx, summaries, item, stmt.forUpdate)
  of hskBreak, hskContinue, hskTrap: discard

## Computes one callable escape summary against current fixed-point summaries.
proc analyze(item: Callable, ctx: Context, summaries: EscapeAnalysis): CallableEscape =
  var w: Walker
  w.report.inputs = item.inputs
  for i, input in item.inputs:
    if input.tracked:
      w.locals.mgetOrPut(input.localId, initHashSet[int]()).incl i
      if item.isNative:
        w.report.inputs[i].reasons.incl erOpaqueCall
        if item.hasIdentityResult: w.report.inputs[i].reasons.incl erReturned
  if item.isNative:
    w.report.uncertainty.incl euNative
    return w.report
  w.changed = true
  while w.changed:
    w.changed = false
    for clause in item.requires: discard w.evaluate(ctx, summaries, clause)
    if item.receiverId >= 0:
      w.scanInvariant(ctx, summaries, item.owner, w.locals.getOrDefault(item.receiverId))
    for stmt in item.body: w.scanStmt(ctx, summaries, item, stmt)
    if item.resultSlot >= 0: w.bindOrigins(item.resultSlot, w.returned)
    for clause in item.ensures: discard w.evaluate(ctx, summaries, clause)
  w.report

## Creates an escape-report input record for a callable parameter.
proc input(p: HirParameter): InputEscape =
  InputEscape(name: p.sourceName, localId: p.localId.value,
    tracked: p.typ.isNominalIdentity)

## Computes context-insensitive callable and identity-site escape summaries.
proc inferEscapes*(program: HirProgram): EscapeAnalysis =
  var ctx: Context
  var items: Table[CallableKey, Callable]
  for cls in program.classes:
    ctx.invariants[cls.sourceName] = Invariant(clauses: cls.invariants,
      receiverId: cls.invariantReceiverLocalId.value)
    for field in cls.fields:
      ctx.fields[(cls.sourceName, field.sourceName, false)] =
        (cls.sourceName, field.behaviorName, field.sourceName, false)
    for field in cls.classFields:
      ctx.fields[(cls.sourceName, field.sourceName, true)] =
        (cls.sourceName, field.behaviorName, field.sourceName, true)
  # A class-only graph is deeply detached by copy. Interface handles and
  # Storage descriptors may preserve reachability, including through cycles.
  var changed = true
  while changed:
    changed = false
    for cls in program.classes:
      if cls.sourceName in ctx.sharedCopy: continue
      for field in cls.fields:
        if field.typ.kind == etkInterface or (field.typ.kind == etkClass and
            (isConcreteStorageTypeName(field.typ.className) or
             field.typ.className in ctx.sharedCopy)):
          ctx.sharedCopy.incl cls.sourceName
          changed = true
          break
  for fn in program.functions:
    var item = Callable(body: fn.body, requires: fn.requires, ensures: fn.ensures,
      resultSlot: fn.ensureResultLocalId.value, receiverId: -1,
      isNative: fn.isNative, hasIdentityResult: fn.result.kind == frSingle and fn.result.typ.isNominalIdentity)
    for p in fn.parameters: item.inputs.add input(p)
    items[functionKey(fn.functionId)] = item
  for cls in program.classes:
    for meth in cls.methods:
      var item = Callable(body: meth.body, requires: meth.requires, ensures: meth.ensures,
        owner: cls.sourceName, resultSlot: meth.ensureResultLocalId.value, receiverId: -1,
        isNative: meth.isNative, hasIdentityResult: meth.result.kind == frSingle and meth.result.typ.isNominalIdentity)
      if meth.kind == mkInstance:
        item.receiverId = meth.receiverLocalId.value
        item.inputs.add InputEscape(name: "self", localId: item.receiverId,
          tracked: meth.methodReceiverType.isNominalIdentity)
      for p in meth.parameters: item.inputs.add input(p)
      for clause in meth.inheritedRequires: item.requires.add clause.expr
      for clause in meth.inheritedEnsures: item.ensures.add clause.expr
      items[methodKey(meth.methodId)] = item
  # Use a monotone fixed point. Inputs are positional, independent of local IDs.
  for key, item in items:
    result.callables[key] = CallableEscape(inputs: item.inputs)
  changed = true
  while changed:
    changed = false
    for key, item in items:
      let fresh = analyze(item, ctx, result)
      let old = result.callables[key]
      if fresh.inputs != old.inputs or fresh.uncertainty != old.uncertainty:
        changed = true
      result.callables[key] = fresh
