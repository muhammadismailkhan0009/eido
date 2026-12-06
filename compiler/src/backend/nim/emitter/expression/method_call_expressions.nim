## Renders class/interface method calls through representation-neutral helpers.

## Renders one class/interface method call.
proc renderMethodCall*(call: hirExpressions.HirMethodCall): string =
  var rootCount = 0
  var rendered = ""

  if call.dispatchKind == hmdInterface:
    rendered = interfaceDispatchName(
      call.ownerType.interfaceName,
      call.methodName
    ) & "(" & renderRootedArgument(call.receiver, renderExpr(call.receiver), rootCount)
    for argument in call.arguments:
      rendered.add ", " & renderRootedArgument(argument, renderExpr(argument), rootCount)
    rendered.add ")"
    return protectCall(rendered, rootCount)

  if call.isNative and
      isConcreteStorageTypeName(call.ownerType.className) and
      call.methodName == "release" and
      call.arguments.len == 1 and
      call.arguments[0].kind == hirExpressions.hekClassFieldAccess:
    let argument = call.arguments[0]
    return classOwnedFieldReleaseName(
      argument.classFieldOwner.className,
      argument.classFieldName
    ) & "()"

  # Fresh constructions and explicit copies initialize a Storage-owned
  # payload directly, rather than first allocating a managed root object.
  if call.kind == mkStatic and
      isConcreteStorageTypeName(call.ownerType.className) and
      call.methodName == "write" and call.arguments.len == 3:
    let value = call.arguments[2]
    let storageOwner = call.ownerType.className
    if value.kind == hirExpressions.hekConstruct and value.typ.kind == etkClass and
        storageElementName(storageOwner) == value.constructedTypeName:
      var construction = storageMethodName(storageOwner, "writeConstruct") &
        "(" & renderExpr(call.arguments[0]) & ", " &
        renderExpr(call.arguments[1])
      for field in value.fields:
        construction.add ", arg_" & fieldName(field.sourceName) &
          " = " & renderExpr(field.value)
      construction.add ")"
      return protectIdentityTemporaries(construction, true)
    if value.kind == hirExpressions.hekClassRelation and
        value.classRelationKind == hirExpressions.hcvrCopy:
      let copying = storageMethodName(storageOwner, "writeCopy") & "(" &
        renderExpr(call.arguments[0]) & ", " &
        renderExpr(call.arguments[1]) & ", " &
        renderExpr(value.relatedValue) & ")"
      return protectIdentityTemporaries(copying, true)

  let typedPayloadBridge = isValueSemanticsSdk(call.ownerType.className) or call.ownerType.className.startsWith("eido.stdlib.resources.ResourceValues<") or
    call.ownerType.className.startsWith("eido.stdlib.concurrency.TaskValues<") or
    call.ownerType.className.startsWith("eido.stdlib.concurrency.NativeTaskRunner<")
  let numericFamily = numericSdkFamily(call.ownerType.className)
  if call.isNative and numericFamily.len > 0:
    let sourceType = if call.methodName == "fromBits": requiredType(call.result.typ)
      else: call.arguments[0].typ
    result = (if numericWidth(sourceType) > 64: "eidoWide" else: "eidoNumeric") & numericFamily & "_" & call.methodName &
      "[" & renderType(sourceType)
    if numericFamily != "Bits":
      result.add ", " & renderType(requiredType(call.result.typ))
    result.add "]("
    for index, argument in call.arguments:
      if index > 0: result.add ", "
      result.add renderExpr(argument)
    result.add ", int64(" & $numericWidth(sourceType) & ")"
    if numericFamily != "Bits":
      result.add ", int64(" & $numericWidth(requiredType(call.result.typ)) & ")"
    result.add ")"
    return

  let renderedName =
    if call.isNative and
        isConcreteStorageTypeName(call.ownerType.className):
      storageMethodName(call.ownerType.className, call.methodName)
    elif call.isNative:
      let nativeName = nativeMethodName(call.ownerType.className, call.methodName)
      if call.ownerType.className == "eido.stdlib.concurrency.NativeScheduler" and
          call.methodName in ["pause", "waitWork", "waitChange", "waitPolicy"] or
          call.ownerType.className == "eido.stdlib.resources.NativeResources" and call.methodName == "pause" or
          call.ownerType.className == "eido.stdlib.concurrency.NativeWorkers" and call.methodName == "park" or
          call.ownerType.className == "eido.stdlib.network.NativeSockets" and call.methodName == "waitReady" or
          call.ownerType.className == "eido.stdlib.concurrency.NativeIoJobs" and call.methodName == "run":
        "eidoWorld_" & nativeName
      else: nativeName
    else:
      methodName(call.methodId, call.ownerType.className, call.methodName)

  rendered = renderedName & "("
  var wroteArgument = false
  if call.kind == mkInstance:
    rendered.add renderRootedArgument(call.receiver, renderExpr(call.receiver), rootCount)
    wroteArgument = true

  for argument in call.arguments:
    if wroteArgument:
      rendered.add ", "
    let code = if call.isNative and not typedPayloadBridge and not isConcreteStorageTypeName(call.ownerType.className):
      renderNativeArgument(argument)
    else: renderExpr(argument)
    rendered.add renderRootedArgument(argument, code, rootCount)
    wroteArgument = true

  rendered.add ")"
  rendered = protectCall(rendered, rootCount)
  if call.isNative and not typedPayloadBridge and not isConcreteStorageTypeName(call.ownerType.className):
    wrapNativeResult(rendered, call.result)
  else:
    rendered
