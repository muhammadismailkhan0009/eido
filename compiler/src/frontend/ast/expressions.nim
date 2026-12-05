## Defines syntax-tree nodes for Eido expressions.
## Example: `-value` becomes a unary negation expression, while `a + 5` becomes a binary expression.

import ../../source/span
import type_references
export type_references

type
  UnaryOp* = enum
    uoNegate,
    uoNot

  ClassValueRelationKind* = enum
    cvrCopy,
    cvrRef

  BinaryOp* = enum
    boAdd,
    boSubtract,
    boMultiply,
    boDivide,
    boEqual,
    boNotEqual,
    boLess,
    boLessEqual,
    boGreater,
    boGreaterEqual,
    boAnd,
    boOr

  ExprKind* = enum
    ekInteger,
    ekFloat,
    ekBoolean,
    ekChar,
    ekString,
    ekNone,
    ekIdentifier,
    ekTypeReference,
    ekCall,
    ekConstruct,
    ekClassRelation,
    ekFieldAccess,
    ekMethodCall,
    ekUnary,
    ekBinary,
    ekExtension

  ConstructionField* = object
    span*: SourceSpan
    name*: string
    value*: Expr

  ## Read-only semantic facts about an already checked capture. No HIR or
  ## compiler-owned mutable symbols cross the frontend/worker boundary.
  TypedFieldFact* = object
    name*: string
    typeName*: string

  TypedOperandFact* = object
    typeName*: string
    typeKind*: string
    optional*: bool
    callableName*: string
    callableKind*: string
    ownerType*: string
    parameterTypes*: seq[string]
    argumentCaptures*: seq[int]
    returnType*: string
    native*: bool
    bindingKind*: string
    fields*: seq[TypedFieldFact]

  ## A library-declared lexical scope; binding names are source captures,
  ## not generated textual substitutions. Indices refer to extensionOperands.
  ScopedExpression* = object
    enabled*: bool
    parameters*: seq[string]
    captureNames*: seq[string]
    valueIndices*: seq[int]
    bodyIndex*: int

  TypedExpansionResult* = object
    expression*: Expr
    privateHelper*: bool
    privateAdapter*: bool
    scopedAdapter*: bool
    adapterKey*: string
    parameterCaptures*: seq[int]

  TypedExpansion* = proc(operands: seq[Expr], captures: seq[string],
    facts: seq[TypedOperandFact], expectedType: string, span: SourceSpan): TypedExpansionResult {.closure.}

  Expr* = ref object
    span*: SourceSpan
    case kind*: ExprKind
    of ekInteger:
      intValue*: int64
    of ekFloat:
      floatValue*: float64
    of ekBoolean:
      boolValue*: bool
    of ekChar:
      charValue*: uint16
    of ekString:
      stringValue*: string
    of ekNone:
      discard
    of ekIdentifier:
      name*: string
    of ekTypeReference:
      referencedTypeRef*: TypeRef
    of ekCall:
      callee*: string
      definitionModule*: string
      arguments*: seq[Expr]
    of ekConstruct:
      constructionTypeRef*: TypeRef
      fields*: seq[ConstructionField]
    of ekClassRelation:
      relationKind*: ClassValueRelationKind
      relatedValue*: Expr
    of ekFieldAccess:
      target*: Expr
      fieldName*: string
    of ekMethodCall:
      receiver*: Expr
      methodName*: string
      methodArguments*: seq[Expr]
    of ekUnary:
      unaryOp*: UnaryOp
      operand*: Expr
    of ekBinary:
      op*: BinaryOp
      left*: Expr
      right*: Expr
    of ekExtension:
      extensionIdentity*: string
      extensionOperands*: seq[Expr]
      extensionCaptures*: seq[string]
      typedExpansion*: TypedExpansion
      extensionScope*: ScopedExpression


## Private parameter identities are compiler-controlled, not source spellings.
proc helperParameterName*(captureIndex: int): string =
  "@helper_parameter_" & $captureIndex

## Opaque identity for an argument of the expected interface method.
proc adapterArgumentName*(index: int): string =
  "@adapter_argument_" & $index


## Reserved, unspellable marker for the adapter's declared result class.
const AdapterResultTypeName* = "@adapter_result"

## Reports whether an operand is evaluated in the enclosing lexical scope.
proc isScopeValue*(scope: ScopedExpression, index: int): bool =
  not scope.enabled or index in scope.valueIndices


## Returns the syntactic name at a static call receiver, including a possible
## behavior qualifier. This is only a candidate: ordinary member analysis must
## still establish that the receiver really denotes the named class/behavior.
proc staticReceiverCandidate*(receiver: Expr): string =
  if receiver.isNil: return ""
  if receiver.kind == ekIdentifier: return receiver.name
  if receiver.kind == ekFieldAccess and receiver.target.kind == ekIdentifier:
    return receiver.target.name
  ""
