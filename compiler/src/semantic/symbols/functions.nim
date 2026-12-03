## Stores and retrieves top-level function symbols. Example: `add(Int, Int) -> Int` is registered before function bodies are analyzed.

import std/[tables, sets, algorithm]
import model
import ../../hir/expressions
import ../../hir/declarations
import ../../hir/statements
import ../../types/function_result
import ../../diagnostics/errors
import ../../frontend/ast/declarations as astDeclarations
import nominals
import ids
import ../../types/model as typeModel
import ../../source/span

type
  ## A checked capture may be a value, a call without a value, or a type
  ## observed while reflecting its schema. None enters target HIR merely by
  ## being inspected.
  TypedCaptureUse* = object
    value*: HirExpr
    call*: HirCall
    methodCall*: HirMethodCall
    hasType*: bool
    typ*: typeModel.EidoType
    span*: SourceSpan

  TypedCaptureValidator* = proc(use: TypedCaptureUse, owner: string) {.closure.}

  PrivateAdapterAnalyzer* = proc(source: astDeclarations.ClassDecl, owner: ClassSymbol,
    functions: FunctionSymbols, classes: NominalSymbols): HirClass {.closure.}

  FunctionDispatcher = object
    signature: EidoType
    declaration: HirFunction

  PrivateHelperState* = ref object
    nextId: int
    declarations: seq[HirFunction]
    referenced: seq[FunctionSymbol]
    dispatchers: seq[FunctionDispatcher]
    nextMethodId: int
    adapters: seq[HirClass]
    adapterKeys: Table[string, string]
    activeAdapters: HashSet[string]
    adapterAnalyzer*: PrivateAdapterAnalyzer

  FunctionSymbols* = object
    byName: Table[string, FunctionSymbol]
    expansionBudget: ref int
    regionDepth*: ref int
    captureValidator*: TypedCaptureValidator
    expansionOwner*: string
    privateHelpers*: PrivateHelperState

## Creates an empty function-symbol registry. Example: program analysis starts with this before registering `main` and `add`.
proc initFunctionSymbols*(validator: TypedCaptureValidator = nil): FunctionSymbols =
  result = FunctionSymbols(byName: initTable[string, FunctionSymbol](), captureValidator: validator)
  new(result.regionDepth)
  new(result.expansionBudget)
  result.expansionBudget[] = 10000

## Checks whether a function name has already been registered. Example: a second `add` declaration is detected as a duplicate.
proc contains*(symbols: FunctionSymbols, name: string): bool =
  name in symbols.byName

## Registers a resolved function symbol. Example: `add(Int, Int) -> Int` is stored before body analysis.
proc add*(symbols: var FunctionSymbols, symbol: FunctionSymbol) =
  symbols.byName[symbol.name] = symbol

## Retrieves a registered function symbol. Example: analyzing `add(10, 20)` looks up the signature for `add`.
proc get*(symbols: FunctionSymbols, name: string): FunctionSymbol =
  symbols.byName[name]


## Bound typed expansion work across the entire declaration universe.
proc consumeExpansion*(symbols: FunctionSymbols): bool =
  if symbols.expansionBudget.isNil: return false
  dec symbols.expansionBudget[]
  symbols.expansionBudget[] >= 0


## Apply resolved-use authorization before semantic facts leave the compiler.
proc validateCapture*(symbols: FunctionSymbols, use: TypedCaptureUse) =
  if not symbols.captureValidator.isNil:
    symbols.captureValidator(use, symbols.expansionOwner)


## Allocate the helper namespace after reserving all ordinary function IDs.
proc initPrivateHelpers*(firstId: int): PrivateHelperState =
  PrivateHelperState(nextId: firstId)

## Append a checked helper to the current analysis only. Private functions are
## absent from source lookup and callable only through compiler-created HIR.
proc registerPrivateHelper*(symbols: FunctionSymbols, helper: HirFunction): HirFunction =
  if symbols.privateHelpers.isNil:
    raise newException(ValueError, "private helper generation is unavailable in this analysis")
  result = helper
  result.compilerPrivate = true
  result.functionId = FunctionId(symbols.privateHelpers.nextId)
  result.sourceName = "@typed_helper_" & $symbols.privateHelpers.nextId
  inc symbols.privateHelpers.nextId
  symbols.privateHelpers.declarations.add result

## Expose completed helpers to the ordinary whole-program HIR passes.
proc privateDeclarations*(state: PrivateHelperState): seq[HirFunction] =
  if not state.isNil: result = state.declarations

## Reserve IDs for generated instance methods after all source methods.
proc configurePrivateAdapters*(state: PrivateHelperState, firstMethodId: int,
    analyzer: PrivateAdapterAnalyzer) =
  state.nextMethodId = firstMethodId
  state.adapterAnalyzer = analyzer

## Allocate a unique method ID in the ordinary method namespace.
proc nextPrivateMethod*(state: PrivateHelperState): MethodId =
  result = MethodId(state.nextMethodId)
  inc state.nextMethodId

## Reuse identical private nominal declarations across repeated analysis of
## a source invocation; reject hash collisions and recursive generation.
proc beginPrivateAdapter*(state: PrivateHelperState, name, key: string): bool =
  if name in state.activeAdapters:
    raise newException(ValueError, "recursive private adapter generation")
  if name in state.adapterKeys:
    if state.adapterKeys[name] != key:
      raise newException(ValueError, "private adapter identity collision")
    return false
  state.adapterKeys[name] = key
  state.activeAdapters.incl name
  true

## Retain a completed private class for the whole-program analysis/backend.
proc finishPrivateAdapter*(state: PrivateHelperState, cls: HirClass) =
  state.activeAdapters.excl cls.sourceName
  state.adapters.add cls

## Expose checked private nominal declarations.
proc privateClasses*(state: PrivateHelperState): seq[HirClass] =
  if not state.isNil: result = state.adapters


## Compute a function's structural type without any nominal allocation.
proc signatureOf*(target: FunctionSymbol): EidoType =
  if target.result.kind == frSingle:
    functionType(target.parameterTypes, true, target.result.typ)
  else:
    functionType(target.parameterTypes, false)

## Mark a checked function identity for the closed-world dispatcher.
proc referenceFunction*(symbols: FunctionSymbols, target: FunctionSymbol, span: SourceSpan): HirExpr =
  if symbols.privateHelpers.isNil: failAt(span, "function reference is unavailable in this analysis")
  if target.isNative: failAt(span, "native function references are not supported")
  let signature = signatureOf(target)
  var found = false
  for candidate in symbols.privateHelpers.referenced:
    if candidate.id.value == target.id.value: found = true
  if not found: symbols.privateHelpers.referenced.add target
  HirExpr(kind: hekFunctionReference, span: span, typ: signature,
    referencedFunctionId: target.id, referencedFunctionName: target.name)

## Reserve one ordinary HIR dispatcher per structural signature. Its body is
## populated after all reference expressions have been checked.
proc dispatcher*(symbols: FunctionSymbols, signature: EidoType, span: SourceSpan): HirFunction =
  let state = symbols.privateHelpers
  if state.isNil: failAt(span, "indirect function calls are unavailable in this analysis")
  for existing in state.dispatchers:
    if existing.signature == signature: return existing.declaration
  result = HirFunction(compilerPrivate: true, span: span,
    functionId: FunctionId(state.nextId), sourceName: "@function_dispatch_" & $state.nextId,
    ensureResultLocalId: LocalId(-1),
    result: if signature.returnsValue: singleResult(signature.callableTypes[^1]) else: noResult())
  inc state.nextId
  result.parameters.add HirParameter(span: span, localId: LocalId(0), sourceName: "@target", typ: signature)
  for i in 0 ..< signature.callableArity:
    result.parameters.add HirParameter(span: span, localId: LocalId(i+1),
      sourceName: "@argument_" & $i, typ: signature.callableTypes[i])
  state.dispatchers.add FunctionDispatcher(signature: signature, declaration: result)

## Build dispatch using ordinary calls and branches. Effect, reachability and
## suspension passes therefore see every compatible address-taken target.
proc completeDispatchers*(state: PrivateHelperState): seq[HirFunction] =
  if state.isNil: return
  var targets = state.referenced
  targets.sort(proc(a, b: FunctionSymbol): int = cmp(a.id.value, b.id.value))
  for entry in state.dispatchers:
    var fn = entry.declaration
    let signature = entry.signature
    var matching: seq[FunctionSymbol]
    for target in targets:
      if signatureOf(target) == entry.signature: matching.add target
    var args: seq[HirExpr]
    for i in 1 ..< fn.parameters.len:
      let parameter = fn.parameters[i]
      args.add HirExpr(kind: hekLocal, span: fn.span, typ: parameter.typ,
        localId: parameter.localId, sourceName: parameter.sourceName)
    let selector = HirExpr(kind: hekLocal, span: fn.span, typ: signature,
      localId: LocalId(0), sourceName: "@target")
    # The invalid selector is never reachable from ordinary checked values.
    # Keep an explicit trap even for an empty target set: unused callbacks and
    # library declarations need not have a target in the current closed world.
    ## Construct a balanced selector tree. All leaves still check identity;
    ## all target edges remain visible to effect and CPS analysis.
    proc branch(lo, hi: int): seq[HirStmt] =
      if lo > hi: return @[HirStmt(kind: hskTrap, span: fn.span)]
      let mid = lo + (hi - lo) div 2
      let target = matching[mid]
      let call = HirCall(span: target.span, functionId: target.id, functionName: target.name,
        arguments: args, result: target.result)
      let invoke = if target.result.kind == frSingle:
        @[HirStmt(kind: hskReturn, span: fn.span,
          value: HirExpr(kind: hekCall, span: fn.span, typ: target.result.typ, call: call))]
      else:
        @[HirStmt(kind: hskCall, span: fn.span, call: call),
          HirStmt(kind: hskReturn, span: fn.span)]
      let identity = HirExpr(kind: hekFunctionReference, span: target.span, typ: signature,
        referencedFunctionId: target.id, referencedFunctionName: target.name)
      let equal = HirExpr(kind: hekBinary, span: fn.span, typ: etBool,
        op: hboEqual, left: selector, right: identity)
      if lo == hi:
        return @[HirStmt(kind: hskIf, span: fn.span, condition: equal,
          thenBranch: invoke, elseBranch: @[HirStmt(kind: hskTrap, span: fn.span)])]
      let less = HirExpr(kind: hekBinary, span: fn.span, typ: etBool,
        op: hboLess, left: selector, right: identity)
      @[HirStmt(kind: hskIf, span: fn.span, condition: equal, thenBranch: invoke,
        elseBranch: @[HirStmt(kind: hskIf, span: fn.span, condition: less,
          thenBranch: branch(lo, mid - 1), elseBranch: branch(mid + 1, hi))])]
    fn.body = branch(0, matching.high)
    result.add fn
