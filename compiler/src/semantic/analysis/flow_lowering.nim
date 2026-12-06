## Lower explicit contextual flow annotations only after ordinary source typing.
## A flow is a lexical scope plus typed task submissions, not a second runtime.
## The original call signatures, argument conversions and dispatch remain HIR.
import std/[tables, sets, sha1]
import ../../diagnostics/errors
import ../../source/span
import ../../frontend/ast/type_references
import ../../frontend/ast/declarations as astDeclarations
import ../../hir/[program, declarations, expressions, statements]
import ../../types/[model, function_result, method_kind, storage]
import ../symbols/ids

const
  sdk = "eido.stdlib.concurrency."
  scopeType = interfaceType(sdk & "TaskScope")
  dependencyType = interfaceType(sdk & "TaskDependencies")

type
  Deferred = object
    handle: HirExpr
    valueType: EidoType
  Deferreds = Table[int, Deferred]
  FlowLowerer = object
    methods: Table[string, Table[string, HirMethod]]
    generated: seq[HirClass]
    submissions: seq[FlowSubmission]
    nextMethod: int
  BodyLowerer = object
    owner: string
    nextLocal: int
    invalidDependencies: HashSet[int]
  Captures = object
    adapterType: EidoType
    fields: seq[HirField]
    values: seq[HirConstructionField]
    dependencies: seq[HirExpr]
    byTask: Table[int, HirExpr]

## Converts a resolved Eido type to the type reference used for flow SDK specialization.
proc flowTypeRef(typ: EidoType, span: SourceSpan): TypeRef =
  result = TypeRef(span: span, isOptional: typ.isOptional)
  if typ.kind == etkFunction:
    result.name = if typ.returnsValue: ReturningFunctionTypeName else: FunctionTypeName
    for child in typ.callableTypes: result.arguments.add flowTypeRef(child, span)
  else:
    result.name = requiredType(typ).displayName

## Returns the canonical specialization key for a flow result type.
proc flowKey(typ: EidoType): string = typeRefKey(flowTypeRef(typ, SourceSpan()))
## Names the SDK operations class specialized for this result type.
proc opsName(typ: EidoType): string = sdk & "FlowOps<" & flowKey(typ) & ">"
## Names the value wrapper that distinguishes a successful optional result from failure.
proc boxName(typ: EidoType): string = sdk & "FlowValue<" & flowKey(typ) & ">"
## Returns the opaque task handle type used for a deferred flow local.
proc taskType(typ: EidoType): EidoType = interfaceType(sdk & "Task<" & boxName(typ) & ">")
## Returns the task body interface implemented by a generated call adapter.
proc taskBodyType(typ: EidoType): EidoType = interfaceType(sdk & "TaskBody<" & boxName(typ) & ">")

## Determines the value type produced by a submitted call, including void work.
proc submissionType(stmt: HirStmt): EidoType =
  case stmt.kind
  of hskVar: stmt.typ
  of hskCall:
    if stmt.call.result.kind == frSingle: stmt.call.result.typ else: etBool
  of hskMethodCall:
    if stmt.methodCall.result.kind == frSingle: stmt.methodCall.result.typ else: etBool
  else: failAt(stmt.span, "flow annotation must mark a call or call initializer")

## Walks a statement tree to discover the SDK specializations needed for flow lowering.
proc collectSeeds(stmt: HirStmt, seeds: var seq[TypeRef], seen: var HashSet[string], hasFlow: var bool) =
  if stmt.isNil: return
  if stmt.flowRegion: hasFlow = true
  if stmt.flowPolicy != 0:
    hasFlow = true
    let typ = submissionType(stmt)
    if typ.kind == etkClass and isConcreteStorageTypeName(typ.className):
      failAt(stmt.span, "raw Storage cannot be a flow result")
    let key = flowKey(typ)
    if key notin seen:
      seen.incl key
      seeds.add TypeRef(span: stmt.span, name: sdk & "FlowOps",
        arguments: @[flowTypeRef(typ, stmt.span)])
  case stmt.kind
  of hskIf:
    for child in stmt.thenBranch: collectSeeds(child, seeds, seen, hasFlow)
    for child in stmt.elseBranch: collectSeeds(child, seeds, seen, hasFlow)
  of hskExists:
    for child in stmt.existsBody: collectSeeds(child, seeds, seen, hasFlow)
  of hskWhile:
    for child in stmt.body: collectSeeds(child, seeds, seen, hasFlow)
  of hskFor:
    collectSeeds(stmt.forInitializer, seeds, seen, hasFlow)
    collectSeeds(stmt.forUpdate, seeds, seen, hasFlow)
    for child in stmt.forBody: collectSeeds(child, seeds, seen, hasFlow)
  else: discard

## Instantiate precisely the flow result types discovered by ordinary checking.
proc flowSeeds*(program: HirProgram): tuple[hasFlow: bool, types: seq[TypeRef]] =
  var seen: HashSet[string]
  for fn in program.functions:
    for stmt in fn.body: collectSeeds(stmt, result.types, seen, result.hasFlow)
  for cls in program.classes:
    for meth in cls.methods:
      for stmt in meth.body: collectSeeds(stmt, result.types, seen, result.hasFlow)

## Builds a typed Boolean literal for synthesized control flow.
proc boolValue(span: SourceSpan, value: bool): HirExpr =
  HirExpr(kind: hekBoolean, span: span, typ: etBool, boolValue: value)
## Builds a typed integer literal for synthesized SDK arguments.
proc intValue(span: SourceSpan, value: int): HirExpr =
  HirExpr(kind: hekInteger, span: span, typ: etInt, intValue: value.int64)

## Resolves a generated call against a checked static SDK method.
proc staticCall(ctx: FlowLowerer, owner, name: string, args: seq[HirExpr], span: SourceSpan): HirMethodCall =
  if owner notin ctx.methods or name notin ctx.methods[owner]:
    failAt(span, "missing flow SDK capability " & owner & "." & name)
  let meth = ctx.methods[owner][name]
  if meth.kind != mkStatic or meth.parameters.len != args.len:
    failAt(span, "invalid flow SDK signature " & owner & "." & name)
  for i, arg in args:
    if arg.typ != meth.parameters[i].typ:
      failAt(span, "invalid generated flow argument for " & name & ": " & arg.typ.displayName &
        " expected " & meth.parameters[i].typ.displayName)
  HirMethodCall(kind: mkStatic, dispatchKind: hmdClass, span: span, ownerType: meth.ownerType,
    methodName: name, methodId: meth.methodId, isNative: meth.isNative, arguments: args, result: meth.result)

## Calls the opaque dependency builder through its checked interface.
proc addPendingDependency(receiver, identity: HirExpr, span: SourceSpan): HirMethodCall =
  if receiver.typ != dependencyType or identity.typ != etInt:
    failAt(span, "invalid dependency builder call")
  HirMethodCall(kind: mkInstance, dispatchKind: hmdInterface, span: span,
    ownerType: receiver.typ, receiver: receiver, methodName: "addIfPending",
    methodId: MethodId(-1), arguments: @[identity], result: singleResult(etInt))

## Wraps a resolved method call as a typed value expression.
proc asValue(call: HirMethodCall): HirExpr =
  if call.result.kind != frSingle: failAt(call.span, "generated flow call must return a value")
  HirExpr(kind: hekMethodCall, span: call.span, typ: call.result.typ, methodCall: call)
## Wraps a resolved method call as a standalone statement.
proc asStmt(call: HirMethodCall): HirStmt =
  HirStmt(kind: hskMethodCall, span: call.span, methodCall: call)
## Builds a reference to the local declared by a generated statement.
proc localValue(stmt: HirStmt): HirExpr =
  HirExpr(kind: hekLocal, span: stmt.span, typ: stmt.typ, localId: stmt.localId, sourceName: stmt.sourceName)
## Allocates a unique local identity for a synthesized flow binding.
proc freshLocal(body: var BodyLowerer, initializer: HirExpr, purpose: string): HirStmt =
  let id = body.nextLocal
  inc body.nextLocal
  HirStmt(kind: hskVar, span: initializer.span, localId: LocalId(id),
    sourceName: "@flow_" & purpose & "_" & $id, typ: initializer.typ, initializer: initializer)

## Clones a resolved function call before rewriting its arguments.
proc copyCall(call: HirCall): HirCall =
  new(result)
  result[] = call[]
  result.arguments = @[]
## Clones a resolved method call before rewriting its receiver or arguments.
proc copyMethod(call: HirMethodCall): HirMethodCall =
  new(result)
  result[] = call[]
  result.arguments = @[]

# General expression visitor preserves the original checked tree and only
# substitutes values selected by the caller. No source names are reparsed.
type Rewrite = proc(expr: HirExpr): HirExpr {.closure.}
## Rebuilds an expression with the supplied transformation applied to its children.
proc rewriteChildren(expr: HirExpr, rewrite: Rewrite): HirExpr =
  if expr.isNil: return nil
  new(result)
  result[] = expr[]
  case expr.kind
  of hekOptionalSome, hekOptionalGet: result.optionalValue = rewrite(expr.optionalValue)
  of hekCall:
    result.call = copyCall(expr.call)
    for arg in expr.call.arguments: result.call.arguments.add rewrite(arg)
  of hekMethodCall:
    result.methodCall = copyMethod(expr.methodCall)
    if expr.methodCall.kind == mkInstance: result.methodCall.receiver = rewrite(expr.methodCall.receiver)
    for arg in expr.methodCall.arguments: result.methodCall.arguments.add rewrite(arg)
  of hekConstruct:
    result.fields = @[]
    for field in expr.fields:
      var value = field
      value.value = rewrite(field.value)
      result.fields.add value
  of hekClassRelation: result.relatedValue = rewrite(expr.relatedValue)
  of hekInterfaceConvert: result.interfaceValue = rewrite(expr.interfaceValue)
  of hekFieldAccess: result.target = rewrite(expr.target)
  of hekUnary: result.operand = rewrite(expr.operand)
  of hekBinary:
    result.left = rewrite(expr.left)
    result.right = rewrite(expr.right)
  else: discard

## Replaces deferred local uses with value demands in ordinary expressions.
proc demand(ctx: FlowLowerer, expr: HirExpr, pending: Deferreds): HirExpr =
  if expr.isNil: return nil
  if expr.kind == hekLocal and expr.localId.value in pending:
    let item = pending[expr.localId.value]
    return asValue(ctx.staticCall(opsName(item.valueType), "demand", @[item.handle], expr.span))
  rewriteChildren(expr, proc(child: HirExpr): HirExpr = ctx.demand(child, pending))

## Adds a checked captured value to the generated call adapter and returns its field read.
proc capture(c: var Captures, value: HirExpr): HirExpr =
  if value.typ.kind == etkClass and isConcreteStorageTypeName(value.typ.className):
    failAt(value.span, "raw Storage cannot cross a flow task boundary; pass a coordinated owning abstraction")
  let field = "capture_" & $c.fields.len
  c.fields.add HirField(span: value.span, behaviorName: "adapter", sourceName: field, typ: value.typ)
  c.values.add HirConstructionField(span: value.span, sourceName: field, value: value)
  HirExpr(kind: hekFieldAccess, span: value.span, typ: value.typ, sourceFieldName: field,
    target: HirExpr(kind: hekLocal, span: value.span, typ: c.adapterType, localId: LocalId(0), sourceName: "receiver"))

## Tests whether an expression refers to a currently deferred flow local.
proc hasDeferred(expr: HirExpr, pending: Deferreds): bool =
  if expr.isNil: return false
  if expr.kind == hekLocal: return expr.localId.value in pending
  var found = false
  discard rewriteChildren(expr, proc(child: HirExpr): HirExpr =
    if hasDeferred(child, pending): found = true
    child)
  found

# A direct deferred argument (or side-effect-free projection) is a readiness
# edge. Nested ordinary calls and potentially effectful compound arguments
# retain normal eager argument evaluation in the submitter.
## Captures a direct deferred dependency or evaluates an ordinary argument at submission.
proc captureArgument(ctx: FlowLowerer, c: var Captures, expr: HirExpr, pending: Deferreds): HirExpr =
  if expr.kind == hekLocal and expr.localId.value in pending:
    let item = pending[expr.localId.value]
    let id = item.handle.localId.value
    if id notin c.byTask:
      c.byTask[id] = c.capture(item.handle)
      c.dependencies.add item.handle
    return asValue(ctx.staticCall(opsName(item.valueType), "readyValue", @[c.byTask[id]], expr.span))
  if expr.kind in {hekOptionalSome, hekOptionalGet, hekInterfaceConvert, hekFieldAccess} and
      hasDeferred(expr, pending):
    let state = addr c
    return rewriteChildren(expr, proc(child: HirExpr): HirExpr =
      ctx.captureArgument(state[], child, pending))
  c.capture(ctx.demand(expr, pending))

## Builds the dependency identity read for a deferred task handle.
proc taskId(handle: HirExpr): HirExpr =
  asValue(HirMethodCall(kind: mkInstance, dispatchKind: hmdInterface,
    span: handle.span, ownerType: handle.typ, methodName: "id", methodId: MethodId(-1),
    receiver: handle, result: singleResult(etInt)))

## Lowers a marked call into an adapter, dependency registration and task submission.
proc submit(ctx: var FlowLowerer, body: var BodyLowerer, stmt: HirStmt,
    pending: Deferreds, scope: HirExpr, repeated: bool): tuple[code: seq[HirStmt], value: Deferred] =
  let typ = submissionType(stmt)
  let key = body.owner & ":" & stmt.span.sourcePath & ":" & $stmt.span.startOffset &
    ":" & $stmt.span.endOffset & ":" & flowKey(typ) & ":" & $stmt.flowPolicy & ":" & $body.nextLocal
  let name = "@flow_adapter_" & $secureHash(key)
  var c = Captures(adapterType: classType(name))
  var taskValue: HirExpr
  var taskCode: seq[HirStmt]
  var call: HirCall
  var meth: HirMethodCall
  case stmt.kind
  of hskVar:
    case stmt.initializer.kind
    of hekCall: call = stmt.initializer.call
    of hekMethodCall: meth = stmt.initializer.methodCall
    else: failAt(stmt.span, "flow initializer must resolve to a call")
  of hskCall: call = stmt.call
  of hskMethodCall: meth = stmt.methodCall
  else: failAt(stmt.span, "invalid flow submission")
  if not call.isNil:
    let deferredCall = copyCall(call)
    for arg in call.arguments: deferredCall.arguments.add ctx.captureArgument(c, arg, pending)
    if call.result.kind == frNone:
      taskCode.add HirStmt(kind: hskCall, span: stmt.span, call: deferredCall)
      taskValue = boolValue(stmt.span, true)
    else:
      taskValue = HirExpr(kind: hekCall, span: call.span, typ: call.result.typ, call: deferredCall)
  else:
    let deferredCall = copyMethod(meth)
    if meth.kind == mkInstance:
      deferredCall.receiver = ctx.captureArgument(c, meth.receiver, pending)
    for arg in meth.arguments: deferredCall.arguments.add ctx.captureArgument(c, arg, pending)
    if meth.result.kind == frNone:
      taskCode.add asStmt(deferredCall)
      taskValue = boolValue(stmt.span, true)
    else: taskValue = asValue(deferredCall)
  let completed = asValue(ctx.staticCall(opsName(typ), "complete", @[taskValue], stmt.span))
  taskCode.add HirStmt(kind: hskReturn, span: stmt.span, value: completed)
  let contract = taskBodyType(typ)
  ctx.generated.add HirClass(compilerPrivate: true, span: stmt.span, sourceName: name,
    behaviors: @[astDeclarations.BehaviorDecl(span: stmt.span, name: "adapter")],
    typ: c.adapterType, implements: @[contract.interfaceName], fields: c.fields,
    methods: @[HirMethod(kind: mkInstance, behaviorName: "adapter", span: stmt.span, methodId: MethodId(ctx.nextMethod),
      ownerType: c.adapterType, sourceName: "run", receiverLocalId: LocalId(0),
      ensureResultLocalId: LocalId(-1), result: singleResult(completed.typ), body: taskCode)])
  inc ctx.nextMethod
  let constructed = HirExpr(kind: hekConstruct, span: stmt.span, typ: c.adapterType,
    constructedTypeName: name, fields: c.values)
  let converted = HirExpr(kind: hekInterfaceConvert, span: stmt.span,
    typ: contract, interfaceValue: constructed)
  # Capture ordinary receiver/arguments before publishing dependency edges.
  let adapter = body.freshLocal(converted, "body")
  result.code.add adapter
  var args = @[scope, localValue(adapter), intValue(stmt.span, stmt.flowPolicy - 1)]
  var submission = "submitIndependent"
  if c.dependencies.len > 0:
    let deps = body.freshLocal(asValue(ctx.staticCall(sdk & "TaskDependencySets", "create", @[], stmt.span)), "dependencies")
    result.code.add deps
    for handle in c.dependencies:
      result.code.add asStmt(addPendingDependency(localValue(deps), taskId(handle), stmt.span))
    args.add localValue(deps)
    submission = "submit"
  let task = body.freshLocal(asValue(ctx.staticCall(opsName(typ), submission, args, stmt.span)), "task")
  result.code.add task
  result.value = Deferred(handle: localValue(task), valueType: typ)
  var submissionInfo = FlowSubmission(owner: body.owner, adapterName: name,
    span: stmt.span, scopeId: scope.localId.value, taskId: task.localId.value,
    repeated: repeated, functionCall: call, methodCall: meth)
  if not call.isNil: submissionInfo.targetName = call.functionName
  else: submissionInfo.targetName = meth.ownerType.displayName & "." & meth.methodName
  for dependency in c.dependencies:
    let id = dependency.localId.value
    if id notin body.invalidDependencies:
      submissionInfo.dependencies.add id
  ctx.submissions.add submissionInfo

## Builds scope-draining operations in reverse lexical nesting order.
proc closeScopes(ctx: FlowLowerer, scopes: seq[HirExpr], fromDepth: int,
    span: SourceSpan): seq[HirStmt] =
  if scopes.len > fromDepth:
    for i in countdown(scopes.high, fromDepth):
      result.add asStmt(ctx.staticCall(sdk & "FlowScopes", "requireFinish", @[scopes[i]], span))

## Identifies statement sequences that cannot reach the normal fallthrough path.
proc alwaysReturns(stmts: seq[HirStmt]): bool =
  if stmts.len == 0: return false
  let last = stmts[^1]
  case last.kind
  of hskReturn: true
  of hskIf:
    if last.flowRegion: alwaysReturns(last.thenBranch)
    else: last.elseBranch.len > 0 and alwaysReturns(last.thenBranch) and alwaysReturns(last.elseBranch)
  else: false

## Rewrites a lexical block, propagating deferred bindings and draining scopes on exits.
proc lowerBlock(ctx: var FlowLowerer, body: var BodyLowerer, stmts: seq[HirStmt],
    inherited: Deferreds, scopes: seq[HirExpr], loopDepth: int, repeated = false): seq[HirStmt] =
  var pending = inherited
  for stmt in stmts:
    if stmt.isNil:
      result.add nil
      continue
    if stmt.flowRegion:
      let defaults = asValue(ctx.staticCall(sdk & "ScopeOptions", "defaults", @[], stmt.span))
      let opened = if stmt.condition.isNil:
        asValue(ctx.staticCall(sdk & "FlowScopes", "openInherited", @[defaults], stmt.span))
      else:
        asValue(ctx.staticCall(sdk & "FlowScopes", "open", @[ctx.demand(stmt.condition, pending), defaults], stmt.span))
      let scope = body.freshLocal(asValue(ctx.staticCall(sdk & "FlowScopes", "requireOpen", @[opened], stmt.span)), "scope")
      var region = @[scope]
      let nested = scopes & @[localValue(scope)]
      region.add ctx.lowerBlock(body, stmt.thenBranch, pending, nested, loopDepth, repeated)
      if not alwaysReturns(stmt.thenBranch):
        region.add ctx.closeScopes(nested, scopes.len, stmt.span)
      result.add HirStmt(kind: hskIf, span: stmt.span, condition: boolValue(stmt.span, true), thenBranch: region)
      continue
    if stmt.flowPolicy != 0:
      if scopes.len == 0: failAt(stmt.span, "flow submission requires an enclosing flow")
      let lowered = ctx.submit(body, stmt, pending, scopes[^1], repeated)
      result.add lowered.code
      if stmt.kind == hskVar: pending[stmt.localId.value] = lowered.value
      continue
    # Plain statements keep source order. Only actual demand may suspend.
    var rewritten: HirStmt
    new(rewritten)
    rewritten[] = stmt[]
    case stmt.kind
    of hskVar: rewritten.initializer = ctx.demand(stmt.initializer, pending)
    of hskAssign:
      if stmt.targetId.value in pending:
        let item = pending[stmt.targetId.value]
        body.invalidDependencies.incl item.handle.localId.value
        let value = ctx.demand(stmt.assignedValue, pending)
        result.add HirStmt(kind: hskAssign, span: stmt.span, targetId: item.handle.localId,
          targetName: item.handle.sourceName,
          assignedValue: asValue(ctx.staticCall(opsName(item.valueType), "immediate", @[value], stmt.span)))
        continue
      rewritten.assignedValue = ctx.demand(stmt.assignedValue, pending)
    of hskFieldSet: rewritten.fieldValue = ctx.demand(stmt.fieldValue, pending)
    of hskClassFieldSet: rewritten.classFieldValue = ctx.demand(stmt.classFieldValue, pending)
    of hskCall:
      rewritten.call = copyCall(stmt.call)
      for arg in stmt.call.arguments: rewritten.call.arguments.add ctx.demand(arg, pending)
    of hskMethodCall:
      rewritten.methodCall = copyMethod(stmt.methodCall)
      if stmt.methodCall.kind == mkInstance:
        rewritten.methodCall.receiver = ctx.demand(stmt.methodCall.receiver, pending)
      for arg in stmt.methodCall.arguments: rewritten.methodCall.arguments.add ctx.demand(arg, pending)
    of hskReturn:
      rewritten.value = ctx.demand(stmt.value, pending)
      if scopes.len > 0:
        if not rewritten.value.isNil:
          let value = body.freshLocal(rewritten.value, "return")
          result.add value
          rewritten.value = localValue(value)
        result.add ctx.closeScopes(scopes, 0, stmt.span)
    of hskIf:
      rewritten.condition = ctx.demand(stmt.condition, pending)
      rewritten.thenBranch = ctx.lowerBlock(body, stmt.thenBranch, pending, scopes, loopDepth, repeated)
      rewritten.elseBranch = ctx.lowerBlock(body, stmt.elseBranch, pending, scopes, loopDepth, repeated)
    of hskExists:
      rewritten.existsValue = ctx.demand(stmt.existsValue, pending)
      rewritten.existsBody = ctx.lowerBlock(body, stmt.existsBody, pending, scopes, loopDepth, repeated)
    of hskWhile:
      rewritten.whileCondition = ctx.demand(stmt.whileCondition, pending)
      rewritten.body = ctx.lowerBlock(body, stmt.body, pending, scopes, scopes.len, true)
    of hskFor:
      let init = ctx.lowerBlock(body, @[stmt.forInitializer], pending, scopes, scopes.len, true)
      let update = ctx.lowerBlock(body, @[stmt.forUpdate], pending, scopes, scopes.len, true)
      if init.len != 1 or update.len != 1:
        failAt(stmt.span, "flow submission in a for header is unsupported")
      rewritten.forInitializer = init[0]
      rewritten.forCondition = ctx.demand(stmt.forCondition, pending)
      rewritten.forUpdate = update[0]
      rewritten.forBody = ctx.lowerBlock(body, stmt.forBody, pending, scopes, scopes.len, true)
    of hskBreak, hskContinue:
      result.add ctx.closeScopes(scopes, loopDepth, stmt.span)
    of hskTrap: discard
    result.add rewritten

## Finds the highest existing local identity in a statement subtree.
proc maxLocal(stmt: HirStmt, highest: var int) =
  if stmt.isNil: return
  case stmt.kind
  of hskVar: highest = max(highest, stmt.localId.value)
  of hskIf:
    for child in stmt.thenBranch: maxLocal(child, highest)
    for child in stmt.elseBranch: maxLocal(child, highest)
  of hskExists:
    for child in stmt.existsBody: maxLocal(child, highest)
  of hskWhile:
    for child in stmt.body: maxLocal(child, highest)
  of hskFor:
    maxLocal(stmt.forInitializer, highest)
    maxLocal(stmt.forUpdate, highest)
    for child in stmt.forBody: maxLocal(child, highest)
  else: discard

## Initializes per-body lowering state without colliding with existing local identities.
proc lowerBody(ctx: var FlowLowerer, owner: string, stmts: seq[HirStmt],
    parameters: seq[HirParameter], receiver, ensures: int): seq[HirStmt] =
  var seen: HashSet[string]
  var types: seq[TypeRef]
  var hasFlow = false
  for stmt in stmts: collectSeeds(stmt, types, seen, hasFlow)
  if not hasFlow: return stmts
  var highest = max(receiver, ensures)
  for param in parameters: highest = max(highest, param.localId.value)
  for stmt in stmts: maxLocal(stmt, highest)
  var body = BodyLowerer(owner: owner, nextLocal: highest + 1)
  ctx.lowerBlock(body, stmts, default(Deferreds), @[], 0)

## All produced tasks are ordinary checked-call HIR adapters. Later effects,
## suspension, GC metadata, reachability and backends see no flow annotations.
proc lowerFlows*(program: var HirProgram) =
  var ctx: FlowLowerer
  for cls in program.classes:
    var methods: Table[string, HirMethod]
    for meth in cls.methods:
      methods[meth.sourceName] = meth
      ctx.nextMethod = max(ctx.nextMethod, meth.methodId.value + 1)
    ctx.methods[cls.sourceName] = methods
  for fn in program.functions.mitems:
    fn.body = ctx.lowerBody(fn.sourceName, fn.body, fn.parameters, -1, fn.ensureResultLocalId.value)
  for cls in program.classes.mitems:
    for meth in cls.methods.mitems:
      meth.body = ctx.lowerBody(cls.sourceName & "." & meth.sourceName, meth.body, meth.parameters,
        (if meth.kind == mkInstance: meth.receiverLocalId.value else: -1), meth.ensureResultLocalId.value)
  program.classes.add ctx.generated
  program.flowSubmissions = ctx.submissions
