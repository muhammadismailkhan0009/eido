## Compile-time class-owned descriptor builder. This first implementation
## accepts a declarative sequence of literal builder calls, not arbitrary
## executable compile-time functions. No target code executes the block.
import std/[tables, sets]
import ../../diagnostics/errors
import ../../frontend/ast/[declarations, statements, expressions]
import ../../types/[model, function_result, method_kind, numeric]
import type_resolution
import ../symbols/[model, nominals]

## Resolves a class source representation declaration into semantic metadata.
proc representationOf*(source: ClassDecl): ValueRepresentation =
  let body = source.representationBody
  if body.len == 0: return
  if source.implements.len > 0 or source.invariants.len > 0:
    failAt(source.span, "representation-defined scalar values cannot implement identity interfaces or invariants")
  if body.len < 3 or body[0].kind != skVar or body[^1].kind != skReturn:
    failAt(source.span, "representation must create a builder, define its shape, then return it")
  let builder = body[0].name
  let init = body[0].initializer
  if init.kind != ekMethodCall or init.receiver.kind != ekIdentifier or
      init.receiver.name != "Representation" or init.methodName != "create" or init.methodArguments.len != 0:
    failAt(init.span, "expected Representation.create()")
  let returned = body[^1].value
  if returned.isNil or returned.kind != ekIdentifier or returned.name != builder:
    failAt(body[^1].span, "representation must return its builder")
  for i in 1 ..< body.high:
    let stmt = body[i]
    if stmt.kind != skCall or stmt.call.kind != ekMethodCall or
        stmt.call.receiver.kind != ekIdentifier or stmt.call.receiver.name != builder:
      failAt(stmt.span, "representation expects literal builder calls")
    let call = stmt.call
    let args = call.methodArguments
    if call.methodName == "conversion":
      if args.len != 2 or args[0].kind != ekString or args[1].kind != ekString:
        failAt(call.span, "conversion expects a Convert operation and class-owned function name")
      if args[0].stringValue notin ["exact", "tryExact", "saturating", "truncateBits", "rounded", "tryRounded"]:
        failAt(call.span, "unknown conversion policy " & args[0].stringValue)
      result.conversions.add ValueOperationBinding(symbol: args[0].stringValue, methodName: args[1].stringValue)
      continue
    if call.methodName in ["binary", "unary"]:
      if args.len != 2 or args[0].kind != ekString or args[1].kind != ekString:
        failAt(call.span, "operator binding expects a symbol and class-owned function name")
      let arity = if call.methodName == "binary": 2 else: 1
      let symbol = args[0].stringValue
      if (arity == 2 and symbol notin ["+", "-", "*", "/", "==", "!=", "<", "<=", ">", ">="]) or
          (arity == 1 and symbol notin ["-", "not"]):
        failAt(call.span, "unsupported custom operator binding: " & symbol)
      for existing in result.operations:
        if existing.arity == arity and existing.symbol == symbol:
          failAt(call.span, "duplicate representation operator " & symbol)
      result.operations.add ValueOperationBinding(symbol: symbol, methodName: args[1].stringValue, arity: arity)
      continue
    if result.kind != vrNone: failAt(call.span, "representation must define exactly one shape")
    case call.methodName
    of "unsignedInteger", "signedInteger", "opaque":
      if args.len != 1 or args[0].kind != ekInteger or args[0].intValue < 1 or args[0].intValue > 1048576:
        failAt(call.span, "representation width must be a positive literal within backend limits")
      result.width = int(args[0].intValue)
      result.kind = if call.methodName == "unsignedInteger": vrUnsigned
        elif call.methodName == "signedInteger": vrSigned else: vrOpaque
      if result.kind in {vrUnsigned, vrSigned} and result.width > 64:
        failAt(call.span, "Nim/C backend does not support executable integer representations above 64 bits")
      if result.kind == vrSigned and result.width < 2:
        failAt(call.span, "Nim/C backend requires signed integer width of at least two bits")
    of "floatingPoint":
      if args.len != 2 or args[0].kind != ekInteger or args[1].kind != ekInteger:
        failAt(call.span, "floatingPoint requires exponent and fraction widths")
      if (args[0].intValue, args[1].intValue) notin [(8'i64,23'i64),(11'i64,52'i64)]:
        failAt(call.span, "Nim/C backend does not support requested floating-point representation; use opaque and custom operations")
      result.kind = vrFloat
      result.exponentBits = int(args[0].intValue)
      result.fractionBits = int(args[1].intValue)
      result.width = 1 + result.exponentBits + result.fractionBits
    of "boolean":
      if args.len != 0: failAt(call.span, "boolean expects no arguments")
      result.kind = vrBoolean
      result.width = 1
    of "value":
      if args.len != 0: failAt(call.span, "value expects no arguments")
      result.kind = vrComposite
    else:
      failAt(call.span, "unknown representation builder operation " & call.methodName)
  if result.kind == vrNone: failAt(source.span, "representation shape is missing")
  if result.kind != vrComposite:
    for field in source.fields:
      if not field.isClassOwned:
        failAt(field.span, "scalar representation cannot declare instance fields")
  if result.kind notin {vrOpaque, vrComposite} and result.operations.len > 0:
    failAt(source.span, "custom operator bindings currently require an opaque representation")

## Resolves composite value representations against the registered field types.
proc resolveCompositeRepresentations*(sources: seq[ClassDecl], classes: var NominalSymbols) =
  var byName = initTable[string, ClassDecl]()
  for source in sources: byName[source.name] = source
  var visiting = initHashSet[string]()
  proc resolve(name: string, registry: var NominalSymbols, active: var HashSet[string]): int =
    var owner = registry.getClass(name)
    if owner.representation.kind != vrComposite or owner.representation.width > 0:
      return owner.representation.width
    if name in active: failAt(owner.span, "recursive inline value representation")
    active.incl name
    var width = 0
    for field in byName[name].fields:
      if field.isClassOwned: continue
      if registry.containsClass(field.typeRef.name):
        discard resolve(field.typeRef.name, registry, active)
      let typ = resolveDeclaredType(field.typeRef, registry)
      let bits = numericWidth(typ)
      if bits <= 0 or typ.isOptional:
        failAt(field.span, "inline value fields must have fixed reference-free representations")
      if bits > 1048576 - width:
        failAt(field.span, "composite representation exceeds backend limit")
      width += bits
    if width == 0: failAt(owner.span, "inline value requires at least one field")
    owner.representation.width = width
    registry.addClass(owner)
    active.excl name
    width
  for source in sources:
    if classes.getClass(source.name).representation.kind == vrComposite:
      discard resolve(source.name, classes, visiting)

## Checks method bindings declared by a value representation.
proc validateRepresentationMethods*(owner: ClassSymbol) =
  if owner.representation.kind == vrNone: return
  let typ = definedValueType(owner.name, owner.representation)
  for binding in owner.representation.operations:
    if not owner.containsMethod(binding.methodName):
      failAt(owner.span, "missing representation operation " & binding.methodName)
    let meth = owner.getMethod(binding.methodName)
    if meth.kind != mkStatic or meth.isNative or meth.parameterTypes.len != binding.arity or meth.result.kind != frSingle:
      failAt(meth.span, "invalid custom representation operator signature")
    for parameter in meth.parameterTypes:
      if parameter != typ: failAt(meth.span, "operator operands must use the declared representation")
    let comparison = binding.symbol in ["==", "!=", "<", "<=", ">", ">="] or binding.symbol == "not"
    if meth.result.typ != (if comparison: etBool else: typ):
      failAt(meth.span, "operator result must match the declared representation or Bool comparison result")


  var conversionKeys = initHashSet[string]()
  for binding in owner.representation.conversions:
    if not owner.containsMethod(binding.methodName):
      failAt(owner.span, "missing representation conversion " & binding.methodName)
    let meth = owner.getMethod(binding.methodName)
    let rounded = binding.symbol in ["rounded", "tryRounded"]
    let fallible = binding.symbol in ["tryExact", "tryRounded"]
    if meth.kind != mkStatic or meth.isNative or meth.parameterTypes.len != (if rounded: 2 else: 1) or
        meth.result.kind != frSingle:
      failAt(meth.span, "invalid custom conversion signature")
    if rounded and meth.parameterTypes[1] != etInt:
      failAt(meth.span, "rounded conversion requires an Int rounding policy")
    if meth.parameterTypes[0].isOptional or meth.result.typ.isOptional != fallible or
        numericWidth(meth.parameterTypes[0]) == 0 or numericWidth(requiredType(meth.result.typ)) == 0 or
        (meth.parameterTypes[0] != typ and requiredType(meth.result.typ) != typ):
      failAt(meth.span, "conversion must connect fixed value types and include the declaring representation")

    let key = binding.symbol & ":" & meth.parameterTypes[0].displayName & "->" & meth.result.typ.displayName
    if key in conversionKeys:
      failAt(meth.span, "duplicate representation conversion " & key)
    conversionKeys.incl key
