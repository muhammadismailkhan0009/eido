## Defines typed, resolved HIR expressions and calls consumed by backends.
## Example: source `-value` becomes typed unary-negation HIR after `value` is resolved.

import ../source/span
import ../types/model
import ../types/function_result
import ../types/method_kind
import ../semantic/symbols/ids

type
  HirUnaryOp* = enum
    huoNegate,
    huoNot

  HirClassValueRelationKind* = enum
    hcvrCopy,
    hcvrRef

  HirMethodDispatchKind* = enum
    hmdClass,
    hmdInterface

  HirBinaryOp* = enum
    hboAdd,
    hboSubtract,
    hboMultiply,
    hboDivide,
    hboEqual,
    hboNotEqual,
    hboLess,
    hboLessEqual,
    hboGreater,
    hboGreaterEqual,
    hboAnd,
    hboOr

  HirExprKind* = enum
    hekFunctionReference,
    hekInteger,
    hekFloating,
    hekBoolean,
    hekChar,
    hekString,
    hekNone,
    hekOptionalSome,
    hekOptionalGet,
    hekLocal,
    hekCall,
    hekConstruct,
    hekClassRelation,
    hekInterfaceConvert,
    hekFieldAccess,
    hekClassFieldAccess,
    hekMethodCall,
    hekUnary,
    hekBinary

  HirConstructionField* = object
    span*: SourceSpan
    sourceName*: string
    value*: HirExpr

  HirCall* = ref object
    span*: SourceSpan
    functionId*: FunctionId
    functionName*: string
    isNative*: bool
    arguments*: seq[HirExpr]
    result*: FunctionResult

  HirMethodCall* = ref object
    span*: SourceSpan
    dispatchKind*: HirMethodDispatchKind
    methodId*: MethodId
    methodName*: string
    isNative*: bool
    ownerType*: EidoType
    arguments*: seq[HirExpr]
    result*: FunctionResult
    case kind*: MethodKind
    of mkInstance:
      receiver*: HirExpr
    of mkStatic:
      discard

  HirExpr* = ref object
    span*: SourceSpan
    typ*: EidoType
    case kind*: HirExprKind
    of hekFunctionReference:
      referencedFunctionId*: FunctionId
      referencedFunctionName*: string
    of hekInteger:
      intValue*: int64
    of hekFloating:
      floatValue*: float64
    of hekBoolean:
      boolValue*: bool
    of hekChar:
      charValue*: uint16
    of hekString:
      stringValue*: string
    of hekNone:
      discard
    of hekOptionalSome, hekOptionalGet:
      optionalValue*: HirExpr
    of hekLocal:
      localId*: LocalId
      sourceName*: string
    of hekCall:
      call*: HirCall
    of hekConstruct:
      constructedTypeName*: string
      checkInvariant*: bool
      fields*: seq[HirConstructionField]
    of hekClassRelation:
      classRelationKind*: HirClassValueRelationKind
      relatedValue*: HirExpr
    of hekInterfaceConvert:
      interfaceValue*: HirExpr
    of hekFieldAccess:
      target*: HirExpr
      sourceFieldName*: string
    of hekClassFieldAccess:
      classFieldOwner*: EidoType
      classFieldName*: string
    of hekMethodCall:
      methodCall*: HirMethodCall
    of hekUnary:
      unaryOp*: HirUnaryOp
      operand*: HirExpr
    of hekBinary:
      op*: HirBinaryOp
      left*: HirExpr
      right*: HirExpr
