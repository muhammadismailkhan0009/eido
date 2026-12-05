## Defines resolved HIR declarations consumed by backends.

import ../source/span
import ../types/model
import ../types/function_result
import ../types/method_kind
import ../semantic/symbols/ids
import statements
import expressions
import ../frontend/ast/declarations as astDeclarations

type
  HirField* = object
    behaviorName*: string
    span*: SourceSpan
    sourceName*: string
    typ*: EidoType

  HirClassField* = object
    behaviorName*: string
    span*: SourceSpan
    sourceName*: string
    typ*: EidoType
    initializer*: HirExpr

  HirParameter* = object
    span*: SourceSpan
    localId*: LocalId
    sourceName*: string
    typ*: EidoType

  HirInheritedContractClause* = object
    interfaceName*: string
    expr*: HirExpr

  HirMethod* = object
    behaviorName*: string
    span*: SourceSpan
    methodId*: MethodId
    sourceName*: string
    isNative*: bool
    ownerType*: EidoType
    parameters*: seq[HirParameter]
    result*: FunctionResult
    inheritedRequires*: seq[HirInheritedContractClause]
    requires*: seq[HirExpr]
    inheritedEnsures*: seq[HirInheritedContractClause]
    ensures*: seq[HirExpr]
    ensureResultLocalId*: LocalId
    body*: seq[HirStmt]
    case kind*: MethodKind
    of mkInstance:
      receiverLocalId*: LocalId
      receiverRepresentation*: ValueRepresentation
    of mkStatic:
      discard

  HirInterfaceMethod* = object
    span*: SourceSpan
    sourceName*: string
    declaringInterface*: string
    parameterTypes*: seq[EidoType]
    parameters*: seq[HirParameter]
    result*: FunctionResult
    requires*: seq[HirExpr]
    ensures*: seq[HirExpr]
    receiverLocalId*: LocalId
    ensureResultLocalId*: LocalId

  HirInterface* = object
    span*: SourceSpan
    sourceName*: string
    typ*: EidoType
    extends*: seq[string]
    methods*: seq[HirInterfaceMethod]

  ## Declarative compile-time source retained for the later layout evaluator.
  ## Not part of target-program executable code.
  HirLayoutSelection* = object
    span*: SourceSpan
    moduleName*: string
    targetName*: string
    layoutName*: string

  HirLayout* = object
    span*: SourceSpan
    sourceName*: string
    targetClass*: string
    bodySource*: string

  HirClass* = object
    behaviors*: seq[astDeclarations.BehaviorDecl]
    representation*: ValueRepresentation
    compilerPrivate*: bool
    span*: SourceSpan
    sourceName*: string
    typ*: EidoType
    implements*: seq[string]
    fields*: seq[HirField]
    classFields*: seq[HirClassField]
    invariants*: seq[HirExpr]
    invariantReceiverLocalId*: LocalId
    methods*: seq[HirMethod]

  HirFunction* = object
    compilerPrivate*: bool
    span*: SourceSpan
    functionId*: FunctionId
    sourceName*: string
    isNative*: bool
    parameters*: seq[HirParameter]
    result*: FunctionResult
    requires*: seq[HirExpr]
    ensures*: seq[HirExpr]
    ensureResultLocalId*: LocalId
    body*: seq[HirStmt]


## Owner remains nominal for method identity; receiver is a value when declared.
proc methodReceiverType*(meth: HirMethod): EidoType =
  if meth.kind == mkInstance and meth.receiverRepresentation.kind != vrNone:
    definedValueType(meth.ownerType.className, meth.receiverRepresentation)
  else: meth.ownerType
