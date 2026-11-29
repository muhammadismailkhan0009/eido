## Converts source type/result syntax into Eido semantic types.
## Example: AST `Int` becomes `etInt`, while omitted `returns` becomes `frNone`.

import ../../diagnostics/errors
import ../../frontend/ast/declarations
import ../../types/model
import ../../types/function_result
import ../symbols/nominals

## Converts source built-in type syntax into a semantic Eido type.
## Example: `TypeRef("Float")` resolves to `etFloat` and String resolves to `etString`.
proc resolveType*(typeRef: TypeRef): EidoType =
  if typeRef.isFunctionTypeRef:
    var types: seq[EidoType]
    for child in typeRef.arguments: types.add resolveType(child)
    return EidoType(kind: etkFunction, callableTypes: types,
      returnsValue: typeRef.name == ReturningFunctionTypeName, isOptional: typeRef.isOptional)
  let base =
    case typeRef.name
    of "Bool": etBool
    of "Byte": etByte
    of "Short": etShort
    of "Int": etInt
    of "Float": etFloat
    of "Char": etChar
    of "String": etString
    else:
      failAt(typeRef.span, "unknown built-in type '" & typeRef.name & "'")

  if typeRef.isOptional: optionalType(base) else: base

## Resolves a field, parameter, or result type from built-ins or registered nominal classes.
## Example: Address resolves to classType("Address") after class-name collection.
proc resolveDeclaredType*(
  typeRef: TypeRef,
  classes: NominalSymbols
): EidoType =
  if typeRef.isFunctionTypeRef:
    var types: seq[EidoType]
    for child in typeRef.arguments: types.add resolveDeclaredType(child, classes)
    return EidoType(kind: etkFunction, callableTypes: types,
      returnsValue: typeRef.name == ReturningFunctionTypeName, isOptional: typeRef.isOptional)
  let base =
    case typeRef.name
    of "Bool": etBool
    of "Byte": etByte
    of "Short": etShort
    of "Int": etInt
    of "Float": etFloat
    of "Char": etChar
    of "String": etString
    else:
      if classes.containsNominal(typeRef.name):
        classes.nominalType(typeRef.name, typeRef.span)
      else:
        failAt(typeRef.span, "unknown type '" & typeRef.name & "'")

  if typeRef.isOptional: optionalType(base) else: base

## Resolves a function's source result declaration.
proc resolveFunctionResult*(
  sourceResult: FunctionResultRef,
  classes: NominalSymbols
): FunctionResult =
  case sourceResult.kind
  of frrNone:
    noResult()
  of frrSingle:
    singleResult(resolveDeclaredType(sourceResult.typeRef, classes))
