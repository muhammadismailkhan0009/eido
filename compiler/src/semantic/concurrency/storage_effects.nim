## Declaration-sensitive backing-storage effects. Descriptor provenance is
## flow-insensitive; neither address equality nor disjoint ranges are proven.
import std/[sets, tables]
import ../../hir/[program, declarations, expressions, statements]
import ../../types/[model, storage, method_kind]
import ../symbols/ids
import ../effects/behavior_effects
import ../effects/suspension/call_graph

type
  StorageOrigin* = tuple[field: FieldEffectKey, input: int]
  Origins = HashSet[StorageOrigin]
  StorageEffects* = object
    reads*, writes*, releases*, returned*: Origins
    opaque*: bool
  StorageAnalysis* = Table[CallableKey, StorageEffects]
  Item = object
    parameters: seq[HirParameter]
    body: seq[HirStmt]
    clauses: seq[HirExpr]
    inputOffset: int
  Context = object
    fields: Table[tuple[owner,member:string,classOwned:bool],FieldEffectKey]
    graph: CallGraph
  Walker = object
    locals: Table[int,Origins]
    effects: StorageEffects
    changed: bool

## Recognizes a resolved Storage capability type.
proc isStorage(typ: EidoType): bool =
  typ.kind == etkClass and isConcreteStorageTypeName(typ.className)

## Unions Storage origin sets and reports whether the destination changed.
proc addAll(target: var Origins, source: Origins): bool =
  for item in source:
    if item notin target:
      target.incl item
      result = true

## Accumulates possible backing-storage origins for a local descriptor.
proc bindLocal(w: var Walker, id: int, values: Origins) =
  if w.locals.mgetOrPut(id,initHashSet[StorageOrigin]()).addAll(values):
    w.changed = true

## Substitutes callable input origins with the caller-provided origin sets.
proc project(values: Origins, args: seq[Origins]): Origins =
  for origin in values:
    if origin.input < 0: result.incl origin
    elif origin.input < args.len: discard result.addAll(args[origin.input])

## Propagates backing-storage origins and effects through an expression.
proc eval(w: var Walker, ctx: Context, summaries: StorageAnalysis, expr: HirExpr): Origins

## Conservatively accounts for Storage arguments passed through opaque operations.
proc unknown(w: var Walker, values: seq[Origins]) =
  for arg in values:
    if arg.len > 0:
      w.effects.opaque = true
      discard w.effects.reads.addAll(arg)
      discard w.effects.writes.addAll(arg)

## Projects a resolved callable Storage summary onto actual argument origins.
proc apply(w: var Walker, summaries: StorageAnalysis, key: CallableKey,
    values: seq[Origins], native: bool): Origins =
  if native or key notin summaries:
    w.unknown(values)
    return
  let e = summaries[key]
  discard w.effects.reads.addAll(project(e.reads,values))
  discard w.effects.writes.addAll(project(e.writes,values))
  discard w.effects.releases.addAll(project(e.releases,values))
  w.effects.opaque = w.effects.opaque or e.opaque
  project(e.returned,values)

## Propagates Storage effects through a resolved function call.
proc evalCall(w: var Walker, ctx: Context, summaries: StorageAnalysis,
    call: HirCall): Origins =
  var args: seq[Origins]
  for arg in call.arguments: args.add w.eval(ctx,summaries,arg)
  w.apply(summaries,functionKey(call.functionId),args,call.isNative)

## Propagates Storage effects through primitives or resolved method calls.
proc evalMethod(w: var Walker, ctx: Context, summaries: StorageAnalysis,
    call: HirMethodCall): Origins =
  var args: seq[Origins]
  if call.kind == mkInstance: args.add w.eval(ctx,summaries,call.receiver)
  for arg in call.arguments: args.add w.eval(ctx,summaries,arg)
  if call.ownerType.isStorage:
    if args.len == 0: return
    case call.methodName
    of "read","compilerRead","readBit","readBits":
      discard w.effects.reads.addAll(args[0])
    of "write","compilerWrite","writeBit","writeBits","fillBits":
      discard w.effects.writes.addAll(args[0])
    of "release":
      discard w.effects.releases.addAll(args[0])
      discard w.effects.writes.addAll(args[0])
    of "copyBits":
      discard w.effects.reads.addAll(args[0])
      if args.len > 2: discard w.effects.writes.addAll(args[2])
    of "view","viewAt","viewBits","slice","compilerFromRaw","compilerRaw",
       "reserveAt","compilerReserveAt","compilerRebaseOwned":
      return args[0]
    of "capacity","strideBytes","capacityBits","strideBits","size","alignment",
       "allocate","allocateRaw","allocateBits","allocatePacked","borrowAddress":
      discard
    else:
      if not call.isNative:
        return w.apply(summaries,methodKey(call.methodId),args,false)
      w.unknown(args)
    return
  if call.dispatchKind == hmdInterface:
    w.unknown(args)
    for key in ctx.graph.implementations.getOrDefault((call.ownerType.interfaceName,call.methodName)):
      discard result.addAll(w.apply(summaries,key,args,false))
  else:
    result = w.apply(summaries,methodKey(call.methodId),args,call.isNative)

## Resolves a Storage descriptor field to its declaration-level origin.
proc fieldOrigin(w: var Walker, ctx: Context, owner, member: string, classOwned: bool): Origins =
  let key = (owner,member,classOwned)
  if key in ctx.fields: result.incl (ctx.fields[key],-1)
  else: w.effects.opaque = true

## Propagates backing-storage origins and effects through an expression.
proc eval(w: var Walker, ctx: Context, summaries: StorageAnalysis, expr: HirExpr): Origins =
  if expr.isNil: return
  case expr.kind
  of hekLocal:
    if expr.typ.isStorage: result = w.locals.getOrDefault(expr.localId.value)
  of hekCall: result = w.evalCall(ctx,summaries,expr.call)
  of hekMethodCall: result = w.evalMethod(ctx,summaries,expr.methodCall)
  of hekFieldAccess:
    discard w.eval(ctx,summaries,expr.target)
    if expr.typ.isStorage:
      result = w.fieldOrigin(ctx,expr.target.typ.className,expr.sourceFieldName,false)
  of hekClassFieldAccess:
    if expr.typ.isStorage:
      result = w.fieldOrigin(ctx,expr.classFieldOwner.className,expr.classFieldName,true)
  of hekConstruct:
    for field in expr.fields: discard w.eval(ctx,summaries,field.value)
  of hekClassRelation: discard w.eval(ctx,summaries,expr.relatedValue)
  of hekInterfaceConvert: discard w.eval(ctx,summaries,expr.interfaceValue)
  of hekOptionalSome,hekOptionalGet: result = w.eval(ctx,summaries,expr.optionalValue)
  of hekUnary: discard w.eval(ctx,summaries,expr.operand)
  of hekBinary:
    discard w.eval(ctx,summaries,expr.left)
    discard w.eval(ctx,summaries,expr.right)
  of hekFunctionReference,hekInteger,hekFloating,hekBoolean,hekChar,hekString,hekNone: discard
  if not expr.typ.isStorage: result.clear()

## Visits one statement and accumulates possible Storage accesses and origins.
proc scan(w: var Walker, ctx: Context, summaries: StorageAnalysis, stmt: HirStmt) =
  if stmt.isNil: return
  case stmt.kind
  of hskVar:
    let origins = w.eval(ctx,summaries,stmt.initializer)
    if stmt.typ.isStorage: w.bindLocal(stmt.localId.value,origins)
  of hskAssign:
    let origins = w.eval(ctx,summaries,stmt.assignedValue)
    if origins.len > 0: w.bindLocal(stmt.targetId.value,origins)
  of hskFieldSet: discard w.eval(ctx,summaries,stmt.fieldValue)
  of hskClassFieldSet: discard w.eval(ctx,summaries,stmt.classFieldValue)
  of hskCall: discard w.evalCall(ctx,summaries,stmt.call)
  of hskMethodCall: discard w.evalMethod(ctx,summaries,stmt.methodCall)
  of hskReturn: discard w.effects.returned.addAll(w.eval(ctx,summaries,stmt.value))
  of hskIf:
    discard w.eval(ctx,summaries,stmt.condition)
    for child in stmt.thenBranch: w.scan(ctx,summaries,child)
    for child in stmt.elseBranch: w.scan(ctx,summaries,child)
  of hskExists:
    discard w.eval(ctx,summaries,stmt.existsValue)
    for child in stmt.existsBody: w.scan(ctx,summaries,child)
  of hskWhile:
    discard w.eval(ctx,summaries,stmt.whileCondition)
    for child in stmt.body: w.scan(ctx,summaries,child)
  of hskFor:
    w.scan(ctx,summaries,stmt.forInitializer)
    discard w.eval(ctx,summaries,stmt.forCondition)
    for child in stmt.forBody: w.scan(ctx,summaries,child)
    w.scan(ctx,summaries,stmt.forUpdate)
  of hskBreak,hskContinue,hskTrap: discard

## Computes one callable Storage summary against current fixed-point summaries.
proc analyze(item: Item, ctx: Context, summaries: StorageAnalysis): StorageEffects =
  var w: Walker
  for i,p in item.parameters:
    if p.typ.isStorage:
      w.locals.mgetOrPut(p.localId.value,initHashSet[StorageOrigin]()).incl(
        (default(FieldEffectKey),i+item.inputOffset))
  w.changed = true
  while w.changed:
    w.changed = false
    for clause in item.clauses: discard w.eval(ctx,summaries,clause)
    for stmt in item.body: w.scan(ctx,summaries,stmt)
  w.effects

## Computes conservative Storage effect summaries to a fixed point.
proc inferStorageEffects*(program: HirProgram): StorageAnalysis =
  var ctx: Context
  ctx.graph = buildCallGraph(program)
  var items: Table[CallableKey,Item]
  for cls in program.classes:
    for field in cls.fields:
      if field.typ.isStorage:
        ctx.fields[(cls.sourceName,field.sourceName,false)] =
          (cls.sourceName,field.behaviorName,field.sourceName,false)
    for field in cls.classFields:
      if field.typ.isStorage:
        ctx.fields[(cls.sourceName,field.sourceName,true)] =
          (cls.sourceName,field.behaviorName,field.sourceName,true)
    for meth in cls.methods:
      if meth.isNative: continue
      var clauses = meth.requires & meth.ensures
      if meth.kind == mkInstance: clauses.add cls.invariants
      for c in meth.inheritedRequires: clauses.add c.expr
      for c in meth.inheritedEnsures: clauses.add c.expr
      items[methodKey(meth.methodId)] = Item(parameters:meth.parameters,body:meth.body,
        clauses:clauses,inputOffset:(if meth.kind == mkInstance: 1 else: 0))
  for fn in program.functions:
    if not fn.isNative:
      items[functionKey(fn.functionId)] = Item(parameters:fn.parameters,body:fn.body,
        clauses:fn.requires & fn.ensures)
  for key in items.keys: result[key] = StorageEffects()
  var changed = true
  while changed:
    changed = false
    for key,item in items:
      let e = analyze(item,ctx,result)
      if e != result[key]:
        result[key] = e
        changed = true

## Extracts declaration-level fields from a set of Storage origins.
proc fieldOrigins*(origins: Origins): HashSet[FieldEffectKey] =
  for origin in origins:
    if origin.input < 0: result.incl origin.field
