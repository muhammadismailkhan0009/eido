## Defines Eido semantic types independently of source spelling or backend representation.
## Primitive/String/class identity is orthogonal to explicit optional state.

type
  ValueRepresentationKind* = enum
    vrNone, vrUnsigned, vrSigned, vrFloat, vrBoolean, vrOpaque, vrComposite
  ValueOperationBinding* = object
    symbol*, methodName*: string
    arity*: int
  ValueRepresentation* = object
    kind*: ValueRepresentationKind
    width*: int
    exponentBits*, fractionBits*: int
    operations*: seq[ValueOperationBinding]
    conversions*: seq[ValueOperationBinding]

  PrimitiveType* = enum
    ptBool,
    ptByte,
    ptShort,
    ptInt,
    ptFloat,
    ptChar,
    ptDefined

  EidoTypeKind* = enum
    etkPrimitive,
    etkString,
    etkClass,
    etkInterface,
    etkFunction

  EidoType* = object
    isOptional*: bool
    case kind*: EidoTypeKind
    of etkPrimitive:
      primitive*: PrimitiveType
      valueName*: string
      representation*: ValueRepresentation
    of etkString:
      discard
    of etkClass:
      className*: string
    of etkInterface:
      interfaceName*: string
    of etkFunction:
      callableTypes*: seq[EidoType]
      returnsValue*: bool

const
  etBool* = EidoType(kind: etkPrimitive, primitive: ptBool)
  etByte* = EidoType(kind: etkPrimitive, primitive: ptByte)
  etShort* = EidoType(kind: etkPrimitive, primitive: ptShort)
  etInt* = EidoType(kind: etkPrimitive, primitive: ptInt)
  etFloat* = EidoType(kind: etkPrimitive, primitive: ptFloat)
  etChar* = EidoType(kind: etkPrimitive, primitive: ptChar)
  etString* = EidoType(kind: etkString)

## Creates a nominal value type with its explicit representation.
proc definedValueType*(name: string, representation: ValueRepresentation): EidoType =
  EidoType(kind: etkPrimitive, primitive: ptDefined, valueName: name,
    representation: representation)

## Recognizes a user-defined primitive representation.
proc isDefinedValue*(typ: EidoType): bool =
  typ.kind == etkPrimitive and typ.primitive == ptDefined

## Recognizes signed and unsigned defined integer representations.
proc isDefinedInteger*(typ: EidoType): bool =
  typ.isDefinedValue and typ.representation.kind in {vrUnsigned, vrSigned}

## Recognizes a defined floating-point representation.
proc isDefinedFloat*(typ: EidoType): bool =
  typ.isDefinedValue and typ.representation.kind == vrFloat

## Recognizes a defined Boolean representation.
proc isDefinedBoolean*(typ: EidoType): bool =
  typ.isDefinedValue and typ.representation.kind == vrBoolean

## Computes the byte width of the storage carrier for a representation.
proc valueCarrierBytes*(representation: ValueRepresentation): int =
  if representation.kind == vrComposite: (representation.width + 7) div 8
  elif representation.width <= 8: 1
  elif representation.width <= 16: 2
  elif representation.width <= 32: 4
  elif representation.width <= 64: 8
  else: (representation.width + 7) div 8

## Creates a nominal non-optional class type.
## Example: classType("Employee") identifies the declared Employee type.
proc classType*(name: string): EidoType =
  EidoType(kind: etkClass, className: name)

## Creates a nominal non-optional interface type.
proc interfaceType*(name: string): EidoType =
  EidoType(kind: etkInterface, interfaceName: name)

## Constructs a structural callable signature; the final element is the
## result type if returnsValue is true. No object identity is involved.
proc functionType*(parameters: seq[EidoType], returnsValue: bool,
    resultType: EidoType = EidoType()): EidoType =
  result = EidoType(kind: etkFunction, callableTypes: parameters, returnsValue: returnsValue)
  if returnsValue: result.callableTypes.add resultType

## Returns the parameter count independent of result arity.
proc callableArity*(typ: EidoType): int =
  typ.callableTypes.len - ord(typ.returnsValue)

## Marks a type as optional without changing its underlying value identity.
## Example: optionalType(etInt) represents source Int?.
proc optionalType*(typ: EidoType): EidoType =
  result = typ
  result.isOptional = true

## Removes optional state after a lexical exists proof.
## Example: requiredType(optionalType(classType("User"))) becomes User.
proc requiredType*(typ: EidoType): EidoType =
  result = typ
  result.isOptional = false

## Compares semantic types including explicit optional state.
## Example: Int and Int? are distinct while two Int? values have the same type.
proc `==`*(left, right: EidoType): bool =
  if left.isOptional != right.isOptional or left.kind != right.kind:
    return false

  case left.kind
  of etkPrimitive:
    left.primitive == right.primitive and
      (left.primitive != ptDefined or left.valueName == right.valueName)
  of etkString:
    true
  of etkClass:
    left.className == right.className
  of etkInterface:
    left.interfaceName == right.interfaceName
  of etkFunction:
    if left.returnsValue != right.returnsValue or left.callableTypes.len != right.callableTypes.len:
      return false
    for i in 0 ..< left.callableTypes.len:
      if left.callableTypes[i] != right.callableTypes[i]: return false
    true

## Returns the human-readable Eido type name including optional suffix.
## Example: classType("Employee") displays Employee while optional Employee displays Employee?.
proc displayName*(typ: EidoType): string =
  let base =
    case typ.kind
    of etkClass:
      typ.className
    of etkInterface:
      typ.interfaceName
    of etkFunction:
      var signature = "function("
      for i in 0 ..< typ.callableArity:
        if i > 0: signature.add ","
        signature.add displayName(typ.callableTypes[i])
      signature.add ")"
      if typ.returnsValue: signature.add " returns " & displayName(typ.callableTypes[^1])
      signature
    of etkString:
      "String"
    of etkPrimitive:
      case typ.primitive
      of ptBool: "Bool"
      of ptByte: "Byte"
      of ptShort: "Short"
      of ptInt: "Int"
      of ptFloat: "Float"
      of ptChar: "Char"
      of ptDefined: typ.valueName

  base & (if typ.isOptional: "?" else: "")

## Reports whether a semantic type is a definitely-present primitive.
proc isPrimitive*(typ: EidoType): bool =
  not typ.isOptional and typ.kind == etkPrimitive

## Reports whether a definitely-present type supports value equality.
## Optional presence is handled structurally through exists rather than equality.
proc isEqualityComparable*(typ: EidoType): bool =
  not typ.isOptional and typ.kind in {etkPrimitive, etkString}

## Reports whether a definitely-present type is an integer-number primitive.
proc isIntegral*(typ: EidoType): bool =
  not typ.isOptional and typ.kind == etkPrimitive and
    typ.primitive in {ptByte, ptShort, ptInt}

## Reports whether a definitely-present type supports numeric arithmetic.
proc isNumericArithmetic*(typ: EidoType): bool =
  not typ.isOptional and typ.kind == etkPrimitive and
    (typ.primitive in {ptInt, ptFloat} or typ.isDefinedInteger or typ.isDefinedFloat)

## Reports whether a definitely-present type supports ordered numeric comparison.
proc isNumeric*(typ: EidoType): bool =
  not typ.isOptional and typ.kind == etkPrimitive and
    (typ.primitive in {ptByte, ptShort, ptInt, ptFloat} or typ.isDefinedInteger or typ.isDefinedFloat)
