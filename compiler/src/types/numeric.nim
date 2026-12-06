## Shared numeric SDK capability classification. Only canonical embedded SDK
## declarations receive generic native lowering; ordinary user generics do not.
import std/strutils
import model

const NumericSdkPrefix* = "eido.stdlib.numeric."
## Identifies canonical generic numeric SDK families.
proc numericSdkFamily*(name: string): string =
  for family in ["Convert", "Bits", "BitCast"]:
    if name == NumericSdkPrefix & family or name.startsWith(NumericSdkPrefix & family & "<"):
      return family

## Returns the logical bit width of a supported primitive type.
proc numericWidth*(typ: EidoType): int =
  if not typ.isPrimitive: return 0
  case typ.primitive
  of ptBool: 1
  of ptByte: 8
  of ptShort, ptChar: 16
  of ptInt, ptFloat: 64
  of ptDefined: typ.representation.width

## Recognizes integer-like numeric carriers, including defined integers.
proc numericInteger*(typ: EidoType): bool =
  typ.isPrimitive and (typ.primitive in {ptByte, ptShort, ptInt, ptChar} or typ.isDefinedInteger)

## Checks the supported source/target representation combinations for a numeric API.
proc numericMethodSupported*(family, name: string, source, target: EidoType): bool =
  if source.numericWidth == 0 or target.numericWidth == 0: return false
  if (source.isDefinedValue and source.representation.kind == vrComposite) or
      (target.isDefinedValue and target.representation.kind == vrComposite): return false
  let sourceFloat = source == etFloat or source.isDefinedFloat
  let targetFloat = target == etFloat or target.isDefinedFloat
  if source.numericWidth > 64 or target.numericWidth > 64:
    if family == "BitCast":
      return source.numericWidth == target.numericWidth and source.representation.kind == vrOpaque and target.representation.kind == vrOpaque
    if family == "Bits" and source.representation.kind == vrOpaque:
      return name != "toBits"
    return false
  case family
  of "Convert":
    let ints = source.numericInteger and target.numericInteger
    let numeric = (source.numericInteger or sourceFloat) and
      (target.numericInteger or targetFloat)
    case name
    of "exact", "tryExact": source == target or numeric or ((source == etBool or source.isDefinedBoolean) and (target == etBool or target.isDefinedBoolean))
    of "saturating", "truncateBits": ints
    of "rounded", "tryRounded": numeric and (sourceFloat or targetFloat)
    else: false
  of "BitCast": source.numericWidth == target.numericWidth
  of "Bits":
    name in ["toBits", "fromBits"] or source.numericInteger or source == etBool or source.isDefinedBoolean or
      (source.isDefinedValue and source.representation.kind == vrOpaque)
  else: false

## General flat-value semantics bridge, independent of collection algorithms.
proc isValueSemanticsSdk*(name: string): bool =
  let base = NumericSdkPrefix & "ValueSemantics"
  name == base or name.startsWith(base & "<")

## Checks whether the bundled flat key semantics support this type.
proc hasDefaultValueKey*(typ: EidoType): bool =
  if typ.isOptional: return false
  if typ.kind == etkString: return true
  if typ.kind != etkPrimitive: return false
  if not typ.isDefinedValue: return true
  if typ.representation.kind notin {vrSigned, vrUnsigned, vrFloat, vrBoolean}: return false
  for op in typ.representation.operations:
    if op.symbol in ["==", "!="]: return false
  true
