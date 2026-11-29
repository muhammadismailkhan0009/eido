## Defines source-level type references independently of declarations and expressions.
## Generic applications are recursive: Result<List<User>, Error> nests TypeRef values.

import ../../source/span

type
  TypeRef* = object
    span*: SourceSpan
    name*: string
    arguments*: seq[TypeRef]
    isOptional*: bool
    extensionIdentity*: string
    extensionCaptures*: seq[string]

  TypeParameterDecl* = object
    span*: SourceSpan
    name*: string


## Compiler-only structural type markers, never source identifiers.
const FunctionTypeName* = "@function"
const ReturningFunctionTypeName* = "@functionResult"

## Reports whether a source type describes a callable signature.
proc isFunctionTypeRef*(typ: TypeRef): bool =
  typ.name in [FunctionTypeName, ReturningFunctionTypeName]

## Encodes a specialized type argument without losing its callable signature.
proc typeRefKey*(typ: TypeRef): string =
  result = typ.name
  if typ.isFunctionTypeRef:
    result.add "<"
    for i, child in typ.arguments:
      if i > 0: result.add ","
      result.add typeRefKey(child)
    result.add ">"
  if typ.isOptional: result.add "?"
