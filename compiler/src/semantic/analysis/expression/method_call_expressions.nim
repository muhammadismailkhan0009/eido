## Resolves class-qualified static calls and value-qualified class/interface calls.

## Analyzes arguments against one resolved class method signature.
proc analyzeMethodArguments(
  expr: astExpressions.Expr,
  target: MethodSymbol,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): seq[HirExpr] =
  if expr.methodArguments.len != target.parameterTypes.len:
    failAt(
      expr.span,
      "method '" & expr.methodName & "' expects " &
        $target.parameterTypes.len & " arguments but got " &
        $expr.methodArguments.len
    )

  for index, argument in expr.methodArguments:
    let expected = target.parameterTypes[index]
    # Inline class slots own their payload: an existing object requires
    # explicit copy, never a stored alias/reference.
    if expr.receiver.kind == astExpressions.ekIdentifier and
        isConcreteStorageTypeName(expr.receiver.name) and
        expr.methodName == "write" and index == 2 and
        expected.kind == etkClass and
        not isConcreteStorageTypeName(expected.className):
      # Inline class payloads are constructed directly, or detached via
      # explicit copy. Bare factory returns could otherwise allocate a
      # managed temporary and silently bit-copy it into manual memory.
      if argument.kind notin {
          astExpressions.ekConstruct, astExpressions.ekClassRelation
      }:
        failAt(argument.span,
          "inline Storage<Class>.write requires direct class construction " &
          "or explicit copy of an existing class object")
      if argument.kind == astExpressions.ekClassRelation and
          argument.relationKind == astExpressions.cvrRef:
        failAt(argument.span,
          "inline Storage<Class> cannot store a ref as an object payload; " &
          "use copy for an independent value or reference the original directly")
      result.add analyzePersistentClassValue(
        argument, expected, locals, functions, classes
      )
    else:
      result.add analyzeExprExpected(
        argument, expected, locals, functions, classes
      )

## Analyzes arguments against one interface method contract.
proc analyzeInterfaceMethodArguments(
  expr: astExpressions.Expr,
  target: InterfaceMethodSymbol,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): seq[HirExpr] =
  if expr.methodArguments.len != target.parameterTypes.len:
    failAt(
      expr.span,
      "interface method '" & expr.methodName & "' expects " &
        $target.parameterTypes.len & " arguments but got " &
        $expr.methodArguments.len
    )

  for index, argument in expr.methodArguments:
    result.add analyzeExprExpected(
      argument,
      target.parameterTypes[index],
      locals,
      functions,
      classes
    )

## Validates that Storage.release receives an owning mutable storage location.
proc validateStorageReleaseOwner(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
) =
  if expr.methodArguments.len != 1:
    return

  let argument = expr.methodArguments[0]
  case argument.kind
  of astExpressions.ekIdentifier:
    if not locals.contains(argument.name) or
        locals.get(argument.name).kind != bkVariable or
        locals.get(argument.name).storageValueProvenance != svpOwned:
      failAt(
        argument.span,
        "Storage.release requires an owning Storage allocation; borrowed views and parameters cannot release backing memory"
      )

  of astExpressions.ekFieldAccess:
    let member = resolveMemberReceiver(argument.target, locals, functions, classes)
    if not member.isStatic and (member.source.kind != astExpressions.ekIdentifier or
        member.source.name != "self"):
      failAt(
        argument.span,
        "Storage.release requires an owning local, self field, or class-owned field"
      )

  else:
    failAt(
      argument.span,
      "Storage.release requires an owning local or self field"
    )

## Resolves a class-qualified call to an inferred static method.
proc analyzeStaticMethodCall(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirMethodCall =
  let owner = classes.getClass(expr.receiver.name)
  if not owner.containsMethod(expr.methodName):
    failAt(
      expr.span,
      "class '" & owner.name & "' has no method '" &
        expr.methodName & "'"
    )

  let target = owner.getMethod(expr.methodName)
  if owner.name in [
      "AlignedHeapBacking", "eido.stdlib.storage.AlignedHeapBacking"
  ] and not isStorageTrustedRuntimeSource(expr.span):
    failAt(expr.span,
      "AlignedHeapBacking is an internal SDK memory runtime helper")
  if isConcreteStorageTypeName(owner.name):
    if target.name in ["allocatePacked", "viewBits", "bitSize"]:
      let element = owner.getMethod("read").result.typ
      if numericWidth(element) == 0:
        failAt(expr.span, "packed Storage requires a non-optional reference-free value representation")
    if isStorageInternalMethodName(target.name) and
        not (if target.name == StorageInternalReleaseNativeAddress:
          isStorageTrustedRuntimeSource(expr.span)
        else:
          isStorageSdkSource(expr.span)):
      failAt(
        expr.span,
        "Storage compiler bridge '" & target.name & "' is not public API"
      )
    if target.name == "release":
      validateStorageReleaseOwner(expr, locals, functions, classes)
  let numericFamily = numericSdkFamily(owner.name)
  if numericFamily.len > 0 and target.isNative:
    let sourceType = if target.name == "fromBits": requiredType(target.result.typ)
      else: target.parameterTypes[0]
    let resultType = if numericFamily == "Bits": sourceType
      else: requiredType(target.result.typ)
    if numericFamily == "Convert":
      var selectedOwner: ClassSymbol
      var selected: MethodSymbol
      var found = false
      var seenOwners: seq[string]
      for typ in [sourceType, resultType]:
        if not typ.isDefinedValue or typ.valueName in seenOwners: continue
        seenOwners.add typ.valueName
        let declaring = classes.getClass(typ.valueName)
        for binding in declaring.representation.conversions:
          if binding.symbol != target.name: continue
          let candidate = declaring.getMethod(binding.methodName)
          if candidate.parameterTypes == target.parameterTypes and candidate.result.typ == target.result.typ:
            if found:
              failAt(expr.span, "ambiguous custom numerical conversion")
            found = true
            selectedOwner = declaring
            selected = candidate
      if found:
        return HirMethodCall(span: expr.span, dispatchKind: hmdClass,
          methodId: selected.id, methodName: selected.name, isNative: false,
          kind: mkStatic, ownerType: selectedOwner.typ,
          arguments: analyzeMethodArguments(expr, selected, locals, functions, classes),
          result: selected.result)
    if not numericMethodSupported(numericFamily, target.name, sourceType, resultType):
      failAt(expr.span, "unsupported numeric operation " & owner.name & "." & target.name)
  if target.kind != mkStatic:
    failAt(
      expr.span,
      "instance method '" & owner.name & "." & target.name &
        "' requires an instance receiver of type " & owner.name
    )

  HirMethodCall(
    span: expr.span,
    dispatchKind: hmdClass,
    methodId: target.id,
    methodName: target.name,
    isNative: target.isNative,
    kind: mkStatic,
    ownerType: owner.typ,
    arguments: analyzeMethodArguments(
      expr,
      target,
      locals,
      functions,
      classes
    ),
    result: target.result
  )

## Resolves an interface-qualified dynamic call through its contract wrapper.
proc analyzeInterfaceMethodCall(
  expr: astExpressions.Expr,
  receiver: HirExpr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirMethodCall =
  let interfaceName = receiver.typ.interfaceName
  if not classes.containsInterfaceMethod(interfaceName, expr.methodName):
    failAt(
      expr.span,
      "interface '" & interfaceName & "' has no method '" &
        expr.methodName & "'"
    )

  let target = classes.getInterfaceMethod(interfaceName, expr.methodName)
  HirMethodCall(
    span: expr.span,
    dispatchKind: hmdInterface,
    methodId: MethodId(-1),
    methodName: target.name,
    isNative: false,
    kind: mkInstance,
    ownerType: receiver.typ,
    receiver: receiver,
    arguments: analyzeInterfaceMethodArguments(
      expr,
      target,
      locals,
      functions,
      classes
    ),
    result: target.result
  )

## Resolve a member invocation, including a structural callback field. Ordinary
## methods retain priority if a class declares both a field and a method.
type MemberInvocation* = tuple[methodCall: HirMethodCall, functionCall: HirCall]

## Resolve a class/interface method or function-valued field with one receiver
## analysis. The checked receiver is also the sole evaluation of that receiver.
proc analyzeMemberInvocation*(expr: astExpressions.Expr, locals: LocalScope,
    functions: FunctionSymbols, classes: NominalSymbols): MemberInvocation =
  if expr.kind != astExpressions.ekMethodCall:
    failAt(expr.span, "expected member invocation")

  let resolved = resolveMemberReceiver(expr.receiver, locals, functions, classes)
  if resolved.isStatic:
    let owner = classes.getClass(resolved.ownerName)
    if not owner.containsMethod(expr.methodName):
      for field in owner.classFields:
        if field.name == expr.methodName and field.typ.kind == etkFunction:
          checkBehaviorAccess(owner, field.behaviorName, resolved.behaviorName,
            expr.span, locals)
          let selector = HirExpr(kind: hekClassFieldAccess, span: expr.span,
            typ: field.typ, classFieldOwner: owner.typ, classFieldName: field.name)
          return (nil, analyzeIndirectCall(selector, expr.methodArguments, expr.span,
            locals, functions, classes))
    else:
      checkBehaviorAccess(owner, owner.getMethod(expr.methodName).behaviorName,
        resolved.behaviorName, expr.span, locals)
    let normalized = astExpressions.Expr(kind: astExpressions.ekMethodCall,
      span: expr.span, receiver: resolved.source, methodName: expr.methodName,
      methodArguments: expr.methodArguments)
    return (analyzeStaticMethodCall(normalized, locals, functions, classes), nil)

  let receiver = resolved.value
  if receiver.typ.isOptional:
    failAt(
      expr.receiver.span,
      "optional value '" & optionalPathKey(expr.receiver) &
        "' requires an exists block before method access"
    )

  if receiver.typ.kind == etkInterface:
    return (analyzeInterfaceMethodCall(expr, receiver, locals, functions, classes), nil)

  if receiver.typ.kind != etkClass and not receiver.typ.isDefinedValue:
    failAt(
      expr.span,
      "method call requires a class or interface receiver but got " &
        receiver.typ.displayName
    )

  let receiverName = if receiver.typ.isDefinedValue: receiver.typ.valueName else: receiver.typ.className
  if not classes.containsClass(receiverName):
    failAt(expr.span, "unknown class type '" & receiverName & "'")

  let owner = classes.getClass(receiverName)
  if not owner.containsMethod(expr.methodName):
    for field in owner.fields:
      if field.name == expr.methodName and field.typ.kind == etkFunction:
        checkBehaviorAccess(owner, field.behaviorName, resolved.behaviorName,
          expr.span, locals)
        var selector = HirExpr(kind: hekFieldAccess, span: expr.span, typ: field.typ,
          target: receiver, sourceFieldName: field.name)
        let path = optionalPathKey(Expr(kind: ekFieldAccess, span: expr.span,
          target: expr.receiver, fieldName: field.name))
        if selector.typ.isOptional and locals.isOptionalProven(path):
          selector = HirExpr(kind: hekOptionalGet, span: expr.span,
            typ: requiredType(selector.typ), optionalValue: selector)
        return (nil, analyzeIndirectCall(selector, expr.methodArguments, expr.span,
          locals, functions, classes))
    failAt(
      expr.span,
      "class '" & owner.name & "' has no method '" &
        expr.methodName & "'"
    )

  let target = owner.getMethod(expr.methodName)
  checkBehaviorAccess(owner, target.behaviorName, resolved.behaviorName,
    expr.span, locals, locals.inheritedInterfaceContract and
      resolved.behaviorName.len == 0 and resolved.source.kind == astExpressions.ekIdentifier and
      resolved.source.name == "self")
  if target.kind != mkInstance:
    failAt(
      expr.span,
      "static method '" & owner.name & "." & target.name &
        "' must be called through " & owner.name & "." &
        target.name & "(...)"
    )

  result.methodCall = HirMethodCall(
    span: expr.span,
    dispatchKind: hmdClass,
    methodId: target.id,
    methodName: target.name,
    isNative: target.isNative,
    kind: mkInstance,
    ownerType: owner.typ,
    receiver: receiver,
    arguments: analyzeMethodArguments(
      expr,
      target,
      locals,
      functions,
      classes
    ),
    result: target.result
  )

## Method-only reflection requires a genuine member method, not an indirect
## function-valued field invocation.
proc analyzeMethodCall*(expr: astExpressions.Expr, locals: LocalScope,
    functions: FunctionSymbols, classes: NominalSymbols): HirMethodCall =
  result = analyzeMemberInvocation(expr, locals, functions, classes).methodCall
  if result.isNil:
    failAt(expr.span, "typed callable decomposition of indirect calls is not supported yet")

## Resolves a method call used as a value and rejects zero-result methods.
proc analyzeValueMethodCall(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirExpr =
  let invocation = analyzeMemberInvocation(expr, locals, functions, classes)
  if not invocation.functionCall.isNil:
    let call = invocation.functionCall
    if call.result.kind == frNone:
      failAt(expr.span, "function reference does not return a value")
    return HirExpr(kind: hekCall, span: expr.span, typ: call.result.typ, call: call)
  let call = invocation.methodCall
  if call.result.kind == frNone:
    failAt(
      expr.span,
      "method '" & call.methodName & "' does not return a value"
    )

  HirExpr(
    kind: hekMethodCall,
    span: expr.span,
    typ: call.result.typ,
    methodCall: call
  )
