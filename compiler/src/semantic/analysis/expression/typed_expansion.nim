## Demand-driven typed expression expansion. The worker sees checked facts,
## not a mutable symbol table, and the generated expression is checked again.

## Describe one resolved value type without backend layout or final effects.
proc describeType(fact: var TypedOperandFact, typ: EidoType) =
  fact.typeName = typ.displayName
  fact.optional = typ.isOptional
  case typ.kind
  of etkPrimitive: fact.typeKind = "primitive"
  of etkString: fact.typeKind = "string"
  of etkClass: fact.typeKind = "class"
  of etkInterface: fact.typeKind = "interface"
  of etkFunction: fact.typeKind = "function"

## Describe a callable's declared parameter/result contract.
proc describeSignature(fact: var TypedOperandFact, parameters: seq[EidoType],
    returns: FunctionResult) =
  for typ in parameters: fact.parameterTypes.add typ.displayName
  if returns.kind == frSingle:
    fact.returnType = returns.typ.displayName
    fact.describeType(returns.typ)
  else:
    fact.returnType = "Void"
    fact.typeName = "Void"
    fact.typeKind = "void"

## Reflect the readable instance-field schema of an already checked class type.
## Storage internals and backend layout are not public syntax metadata.
proc describeFields(fact: var TypedOperandFact, typ: EidoType, source: astExpressions.Expr,
    functions: FunctionSymbols, classes: NominalSymbols) =
  if typ.kind != etkClass or isConcreteStorageTypeName(typ.className): return
  for field in classes.getClass(typ.className).fields:
    functions.validateCapture(TypedCaptureUse(hasType: true, typ: field.typ, span: source.span))
    fact.fields.add TypedFieldFact(name: field.name, typeName: field.typ.displayName)

## Use normal call/value analysis; invalid or inaccessible captures never
## become semantic facts. This does not execute application expressions.
proc describeOperand(source: astExpressions.Expr, locals: LocalScope,
    functions: FunctionSymbols, classes: NominalSymbols, checked: var HirExpr,
    arguments: var seq[HirExpr]): TypedOperandFact =
  case source.kind
  of ekCall:
    let call = analyzeCall(source, locals, functions, classes)
    functions.validateCapture(TypedCaptureUse(call: call))
    if not functions.contains(call.functionName):
      failAt(source.span, "typed callable decomposition of indirect calls is not supported yet")
    arguments = call.arguments
    let target = functions.get(call.functionName)
    result.callableName = target.name
    result.callableKind = "function"
    result.native = target.isNative
    result.describeSignature(target.parameterTypes, target.result)
    if target.result.kind == frSingle:
      result.describeFields(target.result.typ, source, functions, classes)
      checked = HirExpr(kind: hekCall, span: source.span, typ: target.result.typ, call: call)
  of ekMethodCall:
    let call = analyzeMethodCall(source, locals, functions, classes)
    functions.validateCapture(TypedCaptureUse(methodCall: call))
    arguments = call.arguments
    result.ownerType = call.ownerType.displayName
    result.callableName = call.methodName
    result.native = call.isNative
    if call.dispatchKind == hmdInterface:
      result.callableKind = "interface"
      let target = classes.getInterfaceMethod(call.ownerType.interfaceName, call.methodName)
      result.describeSignature(target.parameterTypes, target.result)
      if target.result.kind == frSingle: result.describeFields(target.result.typ, source, functions, classes)
    else:
      result.callableKind = if call.kind == mkStatic: "static" else: "instance"
      let target = classes.getClass(call.ownerType.className).getMethod(call.methodName)
      result.describeSignature(target.parameterTypes, target.result)
      if target.result.kind == frSingle: result.describeFields(target.result.typ, source, functions, classes)
    if call.result.kind == frSingle:
      checked = HirExpr(kind: hekMethodCall, span: source.span, typ: call.result.typ, methodCall: call)
  else:
    let value = if source.kind == ekClassRelation:
      analyzeClassValueRelation(source, locals, functions, classes)
    else: analyzeExpr(source, locals, functions, classes)
    checked = value
    functions.validateCapture(TypedCaptureUse(value: value))
    result.describeType(value.typ)
    result.describeFields(value.typ, source, functions, classes)
    if source.kind == ekIdentifier and locals.contains(source.name):
      case locals.get(source.name).kind
      of bkVariable: result.bindingKind = "local"
      of bkParameter: result.bindingKind = "parameter"
      of bkReceiver: result.bindingKind = "receiver"
      of bkField: result.bindingKind = "field"

## Admit only explicitly captured, already resolved scalar call targets.
## The recipe cannot manufacture source-level identifiers or nominal values.
proc collectPrivateCalls(expression: astExpressions.Expr, authorized: FunctionSymbols,
    isolated: var FunctionSymbols, adapter = false) =
  case expression.kind
  of ekCall:
    if not authorized.contains(expression.callee):
      failAt(expression.span, "unknown private helper call target")
    let target = authorized.get(expression.callee)
    if target.result.kind == frNone:
      if not adapter:
        failAt(expression.span, "private callable has unsupported result type")
    elif (target.result.typ.kind notin {etkPrimitive, etkString} and not adapter) or
        (target.result.typ.kind == etkClass and isConcreteStorageTypeName(target.result.typ.className)):
      failAt(expression.span, "private callable has unsupported result type")
    for typ in target.parameterTypes:
      if (typ.kind notin {etkPrimitive, etkString} and not adapter) or
          (typ.kind == etkClass and isConcreteStorageTypeName(typ.className)):
        failAt(expression.span, "private callable has unsupported parameter type")
    isolated.add target
    for argument in expression.arguments: collectPrivateCalls(argument, authorized, isolated, adapter)
  of ekConstruct:
    if not adapter or expression.constructionTypeRef.name != AdapterResultTypeName:
      failAt(expression.span, "private construction requires the adapter result type")
    for field in expression.fields: collectPrivateCalls(field.value, authorized, isolated, adapter)
  of ekBinary:
    collectPrivateCalls(expression.left, authorized, isolated, adapter)
    collectPrivateCalls(expression.right, authorized, isolated, adapter)
  of ekUnary: collectPrivateCalls(expression.operand, authorized, isolated, adapter)
  of ekInteger, ekFloat, ekBoolean, ekChar, ekString, ekIdentifier: discard
  else: failAt(expression.span, "unsupported private helper expression")

## Type-check a private helper in an isolated parameter scope. The recipe
## cannot include caller locals or arbitrary names; the caller supplies only
## previously checked scalar values, in capture order, exactly once.
proc analyzePrivateHelper(source: astExpressions.Expr, generated: TypedExpansionResult,
    checked: seq[HirExpr], expected: EidoType, hasExpected: bool,
    functions: FunctionSymbols, classes: NominalSymbols): HirExpr =
  if generated.expression.isNil or functions.privateHelpers.isNil:
    failAt(source.span, "private helper generation is unavailable in this context")
  var parameters: seq[HirParameter]
  var arguments: seq[HirExpr]
  var scope = initLocalScope()
  var seen = initHashSet[int]()
  for index in generated.parameterCaptures:
    if index in seen or index < 0 or index >= checked.len:
      failAt(source.span, "invalid private helper parameter order")
    seen.incl index
    let value = checked[index]
    if value.isNil or value.typ.kind notin {etkPrimitive, etkString}:
      failAt(source.span, "private helper parameters must be checked scalar values")
    let name = helperParameterName(index)
    let id = scope.nextLocalId()
    scope.add(name, LocalSymbol(id: id, name: name, typ: value.typ,
      kind: bkParameter, span: source.span, classValueProvenance: cvpNotClass))
    parameters.add HirParameter(span: source.span, localId: id, sourceName: name, typ: value.typ)
    arguments.add value

  # An isolated scope and an allowlist of already checked call targets
  # prohibit implicit runtime captures and arbitrary introduced calls.
  var isolatedFunctions = initFunctionSymbols()
  collectPrivateCalls(generated.expression, functions, isolatedFunctions)
  let body = if hasExpected: analyzeExprExpected(generated.expression, expected, scope, isolatedFunctions, classes)
    else: analyzeExpr(generated.expression, scope, isolatedFunctions, classes)
  if body.typ.kind notin {etkPrimitive, etkString}:
    failAt(source.span, "private helper currently requires a scalar result")
  let helper = functions.registerPrivateHelper(HirFunction(span: source.span,
    parameters: parameters, result: singleResult(body.typ), ensureResultLocalId: LocalId(-1),
    body: @[HirStmt(kind: hskReturn, span: source.span, value: body)]))
  HirExpr(kind: hekCall, span: source.span, typ: body.typ,
    call: HirCall(span: source.span, functionId: helper.functionId, functionName: helper.sourceName,
      arguments: arguments, result: helper.result))

## Rewrite helper parameter references into explicit receiver fields. Method
## parameter references retain their own compiler-only lexical identities.
proc adapterBody(expr: astExpressions.Expr, captures: seq[int], arity: int,
    returns: FunctionResult): astExpressions.Expr =
  case expr.kind
  of ekIdentifier:
    for index in captures:
      if expr.name == helperParameterName(index):
        return Expr(kind: ekFieldAccess, span: expr.span, fieldName: "capture_" & $index,
          target: Expr(kind: ekFieldAccess, span: expr.span, fieldName: "adapter",
            target: Expr(kind: ekIdentifier, span: expr.span, name: "self")))
    for index in 0 ..< arity:
      if expr.name == adapterArgumentName(index): return expr
    failAt(expr.span, "unknown private adapter argument or field")
  of ekCall:
    var args: seq[Expr]
    for arg in expr.arguments: args.add adapterBody(arg, captures, arity, returns)
    Expr(kind: ekCall, span: expr.span, callee: expr.callee, arguments: args)
  of ekConstruct:
    if expr.constructionTypeRef.name != AdapterResultTypeName or returns.kind != frSingle or
        returns.typ.kind != etkClass or isConcreteStorageTypeName(returns.typ.className):
      failAt(expr.span, "adapter result construction requires a concrete class result")
    var fields: seq[ConstructionField]
    for field in expr.fields:
      fields.add ConstructionField(span: field.span, name: field.name,
        value: adapterBody(field.value, captures, arity, returns))
    Expr(kind: ekConstruct, span: expr.span,
      constructionTypeRef: TypeRef(span: expr.span, name: returns.typ.className), fields: fields)
  of ekBinary:
    Expr(kind: ekBinary, span: expr.span, op: expr.op,
      left: adapterBody(expr.left, captures, arity, returns), right: adapterBody(expr.right, captures, arity, returns))
  of ekUnary:
    Expr(kind: ekUnary, span: expr.span, unaryOp: expr.unaryOp,
      operand: adapterBody(expr.operand, captures, arity, returns))
  of ekInteger, ekFloat, ekBoolean, ekChar, ekString: expr
  else: failAt(expr.span, "unsupported private adapter expression")

## Rewrite only lexical references owned by the declared scope. An outer
## local must be explicitly captured, even when a global has the same spelling.
## Source-level self is not the generated closure receiver.
proc rewriteScoped(expr: astExpressions.Expr, scope: ScopedExpression,
    outer: LocalScope, depth = 0): astExpressions.Expr =
  if expr.isNil or depth > 512: failAt(if expr.isNil: SourceSpan() else: expr.span, "invalid scoped body")
  template child(value: Expr): Expr = rewriteScoped(value, scope, outer, depth + 1)
  proc binding(name: string): Expr =
    for i, parameter in scope.parameters:
      if name == parameter:
        return Expr(kind: ekIdentifier, span: expr.span, name: adapterArgumentName(i))
    for i, capture in scope.captureNames:
      if name == capture:
        return Expr(kind: ekFieldAccess, span: expr.span, fieldName: "capture_" & $scope.valueIndices[i],
          target: Expr(kind: ekFieldAccess, span: expr.span, fieldName: "adapter",
            target: Expr(kind: ekIdentifier, span: expr.span, name: "self")))
    if name in ["self", "result"] or outer.contains(name):
      failAt(expr.span, "outer binding '" & name & "' requires an explicit scoped capture")
    nil
  new(result)
  result[] = expr[]
  case expr.kind
  of ekIdentifier:
    let bound = binding(expr.name)
    if not bound.isNil: result = bound
  of ekCall:
    var arguments: seq[Expr]
    for argument in expr.arguments: arguments.add child(argument)
    let bound = if expr.definitionModule.len > 0: nil else: binding(expr.callee)
    if bound.isNil: result.arguments = arguments
    elif bound.kind == ekIdentifier:
      result.callee = bound.name
      result.arguments = arguments
    else:
      result = Expr(kind: ekMethodCall, span: expr.span, receiver: bound.target,
        methodName: bound.fieldName, methodArguments: arguments)
  of ekMethodCall:
    result.receiver = child(expr.receiver)
    result.methodArguments = @[]
    for argument in expr.methodArguments: result.methodArguments.add child(argument)
  of ekFieldAccess: result.target = child(expr.target)
  of ekConstruct:
    result.fields = @[]
    for field in expr.fields:
      result.fields.add ConstructionField(span: field.span, name: field.name, value: child(field.value))
  of ekClassRelation: result.relatedValue = child(expr.relatedValue)
  of ekBinary:
    result.left = child(expr.left)
    result.right = child(expr.right)
  of ekUnary: result.operand = child(expr.operand)
  of ekExtension: failAt(expr.span, "nested typed productions in scoped bodies are not supported yet")
  else: discard

## Encode core syntax structurally so repeated/spliced invocations with
## different bodies cannot accidentally reuse one private class identity.
proc scopedBodyKey(expr: Expr): string =
  if expr.isNil: return "nil"
  result = $expr.kind & ":"
  template part(value: string) =
    block:
      let encoded = value
      result.add $encoded.len & ":" & encoded
  case expr.kind
  of ekIdentifier: part(expr.name)
  of ekInteger: part($expr.intValue)
  of ekFloat: part($expr.floatValue)
  of ekBoolean: part($expr.boolValue)
  of ekChar: part($expr.charValue)
  of ekString: part(expr.stringValue)
  of ekNone: discard
  of ekTypeReference: part(typeRefKey(expr.referencedTypeRef))
  of ekCall:
    part(expr.callee)
    part(expr.definitionModule)
    for arg in expr.arguments: part(scopedBodyKey(arg))
  of ekMethodCall:
    part(scopedBodyKey(expr.receiver))
    part(expr.methodName)
    for arg in expr.methodArguments: part(scopedBodyKey(arg))
  of ekFieldAccess:
    part(scopedBodyKey(expr.target))
    part(expr.fieldName)
  of ekConstruct:
    part(typeRefKey(expr.constructionTypeRef))
    for field in expr.fields:
      part(field.name)
      part(scopedBodyKey(field.value))
  of ekClassRelation:
    part($expr.relationKind)
    part(scopedBodyKey(expr.relatedValue))
  of ekBinary:
    part($expr.op)
    part(scopedBodyKey(expr.left))
    part(scopedBodyKey(expr.right))
  of ekUnary:
    part($expr.unaryOp)
    part(scopedBodyKey(expr.operand))
  of ekExtension: failAt(expr.span, "unexpanded scoped body")

## Use an already resolved semantic type to build a declaration TypeRef.
proc adapterTypeRef(typ: EidoType, span: SourceSpan): TypeRef =
  if typ.kind == etkFunction:
    result = TypeRef(span: span, name: if typ.returnsValue: ReturningFunctionTypeName else: FunctionTypeName,
      isOptional: typ.isOptional)
    for child in typ.callableTypes: result.arguments.add adapterTypeRef(child, span)
  else:
    result = TypeRef(span: span, name: requiredType(typ).displayName, isOptional: typ.isOptional)

## Construct a private implementation of the expected interface. Captures
## use ordinary scalar/interface or explicit copy/ref field relationships. The class/method analyzer
## checks conformance, contracts, result ownership and the generated body.
proc analyzePrivateAdapter(source: astExpressions.Expr, generated: TypedExpansionResult,
    checked: seq[HirExpr], expected: EidoType, hasExpected: bool,
    functions: FunctionSymbols, classes: NominalSymbols): HirExpr =
  let state = functions.privateHelpers
  if state.isNil or state.adapterAnalyzer.isNil:
    failAt(source.span, "private adapter generation is unavailable in this context")
  if not hasExpected or expected.kind != etkInterface:
    failAt(source.span, "private adapter requires an expected interface type")
  let interfaceType = requiredType(expected)
  let interfaceName = interfaceType.interfaceName
  let contracts = classes.requiredInterfaceMethods(interfaceName)
  if contracts.len != 1:
    failAt(source.span, "private adapter requires a single interface method")
  let contract = contracts[0]
  if contract.result.kind == frSingle and contract.result.typ.kind == etkClass and
      isConcreteStorageTypeName(contract.result.typ.className):
    failAt(source.span, "private adapter cannot return Storage")
  for typ in contract.parameterTypes:
    if (not generated.scopedAdapter and typ.kind notin {etkPrimitive, etkString}) or
        (typ.kind == etkClass and isConcreteStorageTypeName(typ.className)):
      failAt(source.span, "unsupported private adapter method parameter type")
  if generated.scopedAdapter and source.extensionScope.parameters.len != contract.parameterTypes.len:
    failAt(source.span, "scoped parameter count does not match expected interface")
  # The name must survive base/runtime reanalysis for memory metadata, unlike
  # numerical semantic IDs. The complete key is checked on deduplication.
  let key = source.span.sourcePath & "\n" & $source.span.startOffset & ":" & $source.span.endOffset &
    "\n" & source.extensionIdentity & "\n" & functions.expansionOwner &
    "\n" & interfaceName & "\n" & generated.adapterKey
  let name = "@typed_adapter_" & $secureHash(key)
  let typ = classType(name)
  let behavior = astDeclarations.BehaviorDecl(span: source.span, name: "adapter")
  var owner = ClassSymbol(name: name, typ: typ, implements: @[interfaceName], span: source.span,
    behaviors: @[behavior])
  var declaration = astDeclarations.ClassDecl(name: name, span: source.span, behaviors: @[behavior],
    implements: @[TypeRef(name: interfaceName, span: source.span)])
  var fields: seq[HirConstructionField]
  var seen = initHashSet[int]()
  for index in generated.parameterCaptures:
    if index in seen or index < 0 or index >= checked.len:
      failAt(source.span, "invalid private adapter capture order")
    seen.incl index
    let value = checked[index]
    if value.isNil:
      failAt(source.span, "private adapter requires a value capture")
    if value.typ.kind == etkClass and
        (value.kind != hekClassRelation or isConcreteStorageTypeName(value.typ.className)):
      failAt(source.span, "private adapter class captures require explicit copy or ref")
    if value.typ.kind notin {etkPrimitive, etkString, etkClass, etkInterface, etkFunction}:
      failAt(source.span, "unsupported private adapter field type")
    let fieldName = "capture_" & $index
    owner.fields.add ClassFieldSymbol(name: fieldName, behaviorName: "adapter", typ: value.typ, span: source.span)
    declaration.fields.add astDeclarations.FieldDecl(name: fieldName, behaviorName: "adapter", span: source.span,
      typeRef: adapterTypeRef(value.typ, source.span))
    fields.add HirConstructionField(span: source.span, sourceName: fieldName, value: value)

  var body: Expr
  if generated.scopedAdapter:
    body = generated.expression
  else:
    var allowlist = initFunctionSymbols()
    collectPrivateCalls(generated.expression, functions, allowlist, adapter = true)
    body = adapterBody(generated.expression, generated.parameterCaptures, contract.parameterTypes.len, contract.result)
  var methodDecl = astDeclarations.FunctionDecl(name: contract.name, behaviorName: "adapter", span: source.span)
  if contract.result.kind == frSingle:
    methodDecl.result = astDeclarations.FunctionResultRef(kind: frrSingle,
      typeRef: adapterTypeRef(contract.result.typ, source.span))
    methodDecl.body = @[astStatements.Stmt(kind: skReturn, span: source.span, value: body)]
  else:
    if body.kind notin {ekCall, ekMethodCall}:
      failAt(source.span, "void private adapter requires a callable body")
    methodDecl.result = astDeclarations.FunctionResultRef(kind: frrNone)
    methodDecl.body = @[astStatements.Stmt(kind: skCall, span: source.span, call: body)]
  for i, parameter in contract.parameterTypes:
    methodDecl.parameters.add astDeclarations.Parameter(name: adapterArgumentName(i),
      span: source.span, typeRef: adapterTypeRef(parameter, source.span))
  declaration.methods.add methodDecl
  # The isolated nominal overlay is needed only while checking the body.
  # The private type cannot appear in a user binding or explicit type name.
  var fresh = false
  try:
    fresh = state.beginPrivateAdapter(name, key)
  except ValueError as error:
    failAt(source.span, error.msg)
  if fresh:
    owner.methods.add MethodSymbol(id: state.nextPrivateMethod(), name: contract.name, behaviorName: "adapter",
      kind: mkInstance, parameterTypes: contract.parameterTypes, result: contract.result, span: source.span)
    var overlay = classes
    overlay.addClass owner
    let cls = state.adapterAnalyzer(declaration, owner, functions, overlay)
    state.finishPrivateAdapter(cls)
  let constructed = HirExpr(kind: hekConstruct, span: source.span, typ: typ,
    constructedTypeName: name, fields: fields)
  let converted = HirExpr(kind: hekInterfaceConvert, span: source.span,
    typ: interfaceType, interfaceValue: constructed)
  if expected.isOptional: liftOptionalValue(converted, expected) else: converted

## A noncapturing lexical body may become a structural function reference.
## The generated function uses normal checked HIR and address-taken dispatch.
proc analyzeScopedFunction(source: Expr, body: Expr, expected: EidoType,
    functions: FunctionSymbols, classes: NominalSymbols): HirExpr =
  let signature = requiredType(expected)
  if source.extensionScope.captureNames.len != 0:
    failAt(source.span, "capturing scoped expressions require an expected interface")
  if source.extensionScope.parameters.len != signature.callableArity:
    failAt(source.span, "scoped parameter count does not match expected function type")
  if signature.returnsValue and signature.callableTypes[^1].kind notin {etkPrimitive, etkString, etkFunction}:
    failAt(source.span, "noncapturing scoped functions currently require scalar or function results")
  var scope = initLocalScope()
  var parameters: seq[HirParameter]
  var types: seq[EidoType]
  for i in 0 ..< signature.callableArity:
    let typ = signature.callableTypes[i]
    if typ.kind == etkClass and isConcreteStorageTypeName(typ.className):
      failAt(source.span, "scoped function cannot accept Storage")
    let name = adapterArgumentName(i)
    let id = scope.nextLocalId()
    scope.add(name, LocalSymbol(name: name, id: id, typ: typ, kind: bkParameter,
      span: source.span, classValueProvenance: if typ.kind == etkClass: cvpExisting else: cvpNotClass))
    parameters.add HirParameter(span: source.span, localId: id, sourceName: name, typ: typ)
    types.add typ
  var statements: seq[HirStmt]
  var returns = noResult()
  if signature.returnsValue:
    let value = analyzeExprExpected(body, signature.callableTypes[^1], scope, functions, classes)
    functions.validateCapture(TypedCaptureUse(value: value))
    returns = singleResult(value.typ)
    statements.add HirStmt(kind: hskReturn, span: source.span, value: value)
  else:
    case body.kind
    of ekCall:
      let call = analyzeCall(body, scope, functions, classes)
      functions.validateCapture(TypedCaptureUse(call: call))
      statements.add HirStmt(kind: hskCall, span: source.span, call: call)
    of ekMethodCall:
      let invocation = analyzeMemberInvocation(body, scope, functions, classes)
      if not invocation.functionCall.isNil:
        functions.validateCapture(TypedCaptureUse(call: invocation.functionCall))
        statements.add HirStmt(kind: hskCall, span: source.span, call: invocation.functionCall)
      else:
        functions.validateCapture(TypedCaptureUse(methodCall: invocation.methodCall))
        statements.add HirStmt(kind: hskMethodCall, span: source.span, methodCall: invocation.methodCall)
    else: failAt(body.span, "void scoped function requires a callable body")
    statements.add HirStmt(kind: hskReturn, span: source.span)
  let helper = functions.registerPrivateHelper(HirFunction(span: source.span,
    parameters: parameters, result: returns, ensureResultLocalId: LocalId(-1), body: statements))
  result = functions.referenceFunction(FunctionSymbol(id: helper.functionId,
    name: helper.sourceName, parameterTypes: types, result: helper.result, span: source.span), source.span)
  if expected.isOptional: result = liftOptionalValue(result, expected)

## Elaborate a scoped production with explicit capture initializers and a
## deferred expression body. No caller locals enter the generated method.
proc analyzeScopedExtension(source: Expr, expected: EidoType, hasExpected: bool,
    locals: LocalScope, functions: FunctionSymbols, classes: NominalSymbols): HirExpr =
  let scope = source.extensionScope
  if not hasExpected or expected.kind notin {etkFunction, etkInterface}:
    failAt(source.span, "scoped expression requires an expected function or interface type")
  var facts = newSeq[TypedOperandFact](source.extensionOperands.len)
  var checked = newSeq[HirExpr](source.extensionOperands.len)
  for i, operand in source.extensionOperands:
    if not scope.isScopeValue(i):
      facts[i].typeKind = "syntax"
      continue
    let value = if operand.kind == ekClassRelation:
      analyzeClassValueRelation(operand, locals, functions, classes)
    else: analyzeExpr(operand, locals, functions, classes)
    functions.validateCapture(TypedCaptureUse(value: value))
    checked[i] = value
    facts[i].describeType(value.typ)
    facts[i].describeFields(value.typ, operand, functions, classes)
  var expansion = source.typedExpansion(source.extensionOperands, source.extensionCaptures,
    facts, expected.displayName, source.span)
  if not expansion.scopedAdapter:
    failAt(source.span, "scoped production must return a scoped adapter recipe")
  expansion.expression = rewriteScoped(source.extensionOperands[scope.bodyIndex], scope, locals)
  expansion.parameterCaptures = scope.valueIndices
  expansion.adapterKey.add scopedBodyKey(expansion.expression)
  if expected.kind == etkFunction:
    return analyzeScopedFunction(source, expansion.expression, expected, functions, classes)
  analyzePrivateAdapter(source, expansion, checked, expected, hasExpected, functions, classes)

## Expand with the current lexical context and enforce the initial scalar-only
## result boundary. Captured AST is already qualified/specialized, and the
## native recipe decoder forbids new names, calls, statements and declarations.
proc analyzeTypedExtension(expr: astExpressions.Expr, expected: EidoType, hasExpected: bool,
    locals: LocalScope, functions: FunctionSymbols, classes: NominalSymbols): HirExpr =
  if expr.typedExpansion.isNil:
    failAt(expr.span, "unexpanded syntax reached semantic analysis")
  if not functions.consumeExpansion():
    failAt(expr.span, "typed expansion budget exceeded")
  if expr.extensionScope.enabled:
    return analyzeScopedExtension(expr, expected, hasExpected, locals, functions, classes)
  var facts: seq[TypedOperandFact]
  var checked: seq[HirExpr]
  var callArguments: seq[seq[HirExpr]]
  var operands = expr.extensionOperands
  for operand in expr.extensionOperands:
    var value: HirExpr
    var arguments: seq[HirExpr]
    facts.add describeOperand(operand, locals, functions, classes, value, arguments)
    checked.add value
    callArguments.add arguments
  # Append children after original captures, retaining their resolved contextual
  # types and HIR. The parent call was already authorized, including its children.
  # Never reanalyze or execute the captured application to extract its arguments.
  for i, arguments in callArguments:
    for j, argument in arguments:
      if operands.len >= 4096:
        failAt(expr.span, "typed capture operand budget exceeded")
      let invocation = expr.extensionOperands[i]
      let source = if invocation.kind == ekMethodCall: invocation.methodArguments[j]
        else: invocation.arguments[j]
      facts[i].argumentCaptures.add operands.len
      var fact: TypedOperandFact
      fact.describeType(argument.typ)
      fact.describeFields(argument.typ, source, functions, classes)
      facts.add fact
      operands.add source
      checked.add argument
  var expansion = expr.typedExpansion(operands, expr.extensionCaptures,
    facts, (if hasExpected: expected.displayName else: ""), expr.span)
  # Original captures and extracted children share one arena, but allocation
  # order of handles must not reorder runtime evaluation across source captures.
  let selected = expansion.parameterCaptures.toHashSet()
  if selected.len != expansion.parameterCaptures.len:
    failAt(expr.span, "duplicate private capture")
  var ordered: seq[int]
  for i in 0 ..< expr.extensionOperands.len:
    if i in selected: ordered.add i
    for child in facts[i].argumentCaptures:
      if child in selected: ordered.add child
  if ordered.len != selected.len:
    failAt(expr.span, "invalid private capture")
  expansion.parameterCaptures = ordered
  if expansion.scopedAdapter: failAt(expr.span, "scoped adapter requires a scoped production")
  if expansion.privateAdapter:
    return analyzePrivateAdapter(expr, expansion, checked, expected, hasExpected, functions, classes)
  for operand in expr.extensionOperands:
    if operand.kind == ekClassRelation:
      failAt(operand.span, "copy/ref captures require private adapter field generation")
  if expansion.privateHelper:
    return analyzePrivateHelper(expr, expansion, checked, expected, hasExpected, functions, classes)
  let generated = expansion.expression
  if generated.isNil or generated.kind in {ekIdentifier, ekExtension, ekClassRelation, ekNone}:
    failAt(expr.span, "typed expansion requires a core scalar expression (not a bare binding)")
  result = if hasExpected: analyzeExprExpected(generated, expected, locals, functions, classes)
    else: analyzeExpr(generated, locals, functions, classes)
  if result.typ.kind notin {etkPrimitive, etkString}:
    failAt(expr.span, "typed expansion currently requires a scalar result; nominal ownership is not supported")
