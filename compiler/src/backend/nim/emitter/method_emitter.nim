## Renders class-owned Eido methods as Nim procedures.
## Instance methods receive a hidden receiver; inferred static methods do not.

import ../../../compile_time/model
import ../../../hir/declarations as hirDeclarations
import ../../../semantic/symbols/ids
import ../../../hir/expressions as hirExpressions
import ../../../types/function_result
import ../../../types/method_kind
import ../../../types/storage
import ../../../source/span
import runtime_bindings
import names
import type_emitter
import statement_emitter
import contract_emitter
import normal_exit
import instrumentation_emitter

## Reports whether one Eido Storage<T>.release method consumes its descriptor in place.
proc isTypedStorageRelease(methodDecl: hirDeclarations.HirMethod): bool =
  methodDecl.kind == mkStatic and
    methodDecl.sourceName == "release" and
    isConcreteStorageTypeName(methodDecl.ownerType.className) and
    not isRawStorageTypeName(methodDecl.ownerType.className) and
    methodDecl.parameters.len == 1

## Renders one generated method signature with a receiver only for instance methods.
proc renderMethodSignature*(methodDecl: hirDeclarations.HirMethod): string =
  let renderedMethodName = methodName(
    methodDecl.methodId,
    methodDecl.ownerType.className,
    methodDecl.sourceName
  )
  result = "proc " & renderedMethodName & "("

  var hasPreviousParameter = false
  if methodDecl.kind == mkInstance:
    result.add localName(methodDecl.receiverLocalId, "receiver") &
      ": " & renderType(methodDecl.methodReceiverType)
    hasPreviousParameter = true

  for index, parameter in methodDecl.parameters:
    if hasPreviousParameter:
      result.add ", "
    result.add localName(parameter.localId, parameter.sourceName) & ": "
    if methodDecl.isTypedStorageRelease and index == 0:
      result.add "var "
    result.add renderType(parameter.typ)
    hasPreviousParameter = true

  result.add ")"
  if methodDecl.result.kind == frSingle:
    result.add ": " & renderType(methodDecl.result.typ)

## Renders one complete generated method body.
proc renderMethod*(
  methodDecl: hirDeclarations.HirMethod,
  enforceInvariant: bool = false,
  memoryMetadata: CompileTimeMemoryMetadata = CompileTimeMemoryMetadata(),
  runtimeBindings: RuntimeBindings = RuntimeBindings()
): string =
  result.add renderMethodSignature(methodDecl) & " =\n"

  # Compiler/runtime substrate methods consume or implement memory policy; they
  # must not recursively report their own lexical lifetime/boundary events.
  # Storage stays a public SDK module, but its implementation sits below every
  # memory policy and is therefore instrumentation-exempt as well.
  let suppressMemoryInstrumentation =
    methodDecl.span.isHiddenRuntime or
    isStorageSdkSource(methodDecl.span)
  let identityValues =
    if suppressMemoryInstrumentation:
      @[]
    else:
      memoryMetadata.identityValuesForMethod(
        methodDecl.ownerType.className, methodDecl.sourceName
      )
  if memoryMetadata.types.len > 0 and not suppressMemoryInstrumentation:
    result.add renderMethodValuePreamble(methodDecl, identityValues, runtimeBindings)

  let hasInvariant = enforceInvariant and methodDecl.kind == mkInstance
  let receiverName =
    if methodDecl.kind == mkInstance:
      localName(methodDecl.receiverLocalId, "receiver")
    else:
      ""

  var effectiveEnsures: seq[hirExpressions.HirExpr]
  for inherited in methodDecl.inheritedEnsures:
    effectiveEnsures.add inherited.expr
  for clause in methodDecl.ensures:
    effectiveEnsures.add clause

  var resultIdentityValueId = -1
  for value in identityValues:
    if effectiveEnsures.len > 0 and methodDecl.result.kind == frSingle and
        value.localId == methodDecl.ensureResultLocalId.value:
      resultIdentityValueId = value.localId

  let exitContext = NormalExitContext(
    contractClauses: effectiveEnsures,
    contractMessage: "ensure contract failed in method '" &
      methodDecl.sourceName & "'",
    resultBindingName:
      if effectiveEnsures.len > 0 and methodDecl.result.kind == frSingle:
        localName(methodDecl.ensureResultLocalId, "result")
      else:
        "",
    invariantOwner:
      if hasInvariant: methodDecl.ownerType.className else: "",
    invariantReceiver: receiverName,
    ownerClassName: methodDecl.ownerType.className,
    instrumentationEnabled:
      memoryMetadata.types.len > 0 and not suppressMemoryInstrumentation,
    identityValueIds: identityValues.identityValueIds,
    resultIdentityValueId: resultIdentityValueId,
    runtimeBindings: runtimeBindings
  )

  if hasInvariant:
    result.add renderInvariantValidation(exitContext, 2)

  for inherited in methodDecl.inheritedRequires:
    result.add renderContractCheck(
      inherited.expr,
      "require contract inherited from interface '" &
        inherited.interfaceName & "' failed in method '" &
        methodDecl.sourceName & "'",
      2
    )

  for clause in methodDecl.requires:
    result.add renderContractCheck(
      clause,
      "require contract failed in method '" & methodDecl.sourceName & "'",
      2
    )

  if methodDecl.body.len == 0:
    if exitContext.hasNormalExitChecks:
      result.add renderNormalExitChecks(exitContext, 2)
    elif methodDecl.inheritedRequires.len == 0 and
        methodDecl.requires.len == 0 and
        not hasInvariant:
      result.add "  discard\n"
  else:
    for stmt in methodDecl.body:
      result.add renderStmtAt(stmt, 2, exitContext)
    if methodDecl.result.kind == frNone:
      result.add renderNormalExitChecks(exitContext, 2)

  if methodDecl.isTypedStorageRelease:
    let storageParameter = methodDecl.parameters[0]
    result.add "  " & localName(
      storageParameter.localId,
      storageParameter.sourceName
    ) & " = default(" & renderType(storageParameter.typ) & ")\n"
