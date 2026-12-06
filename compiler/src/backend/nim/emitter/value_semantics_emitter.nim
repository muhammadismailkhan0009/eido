## Type-directed default hashing and equality. No collection algorithm lives here.
import ../../../hir/program
import ../../../types/[model, numeric]
import names
import type_emitter

## Emits the native flat-value capability wrappers for specialized SDK methods.
proc renderValueSemanticsSupport*(program: HirProgram): string =
  for owner in program.classes:
    if not isValueSemanticsSdk(owner.sourceName): continue
    var typ: EidoType
    for meth in owner.methods:
      if meth.sourceName == "hash":
        typ = meth.parameters[0].typ
    let supported = hasDefaultValueKey(typ)
    let t = renderType(typ)
    let message = "raise newException(ValueError, \"no default hash/equality for this representation; provide an explicit policy\")"
    let prefix = nativeMethodName(owner.sourceName, "requireFlat")
    result.add "proc " & prefix & "() = discard\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "requireDefault") & "() = " &
      (if supported: "discard" else: message) & "\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "hash") & "(value: " & t & "): int64 =\n"
    if not supported:
      result.add "  " & message & "\n"
    elif typ.kind == etkString:
      result.add "  var h = 14695981039346656037'u64\n"
      result.add "  var i = 0'i64\n  let length = " & stringLengthName() & "(value)\n"
      result.add "  while i < length:\n    h = (h xor uint64(cast[uint8](" & stringByteAtName() & "(value, i)))) * 1099511628211'u64\n    inc i\n"
      result.add "  eidoHashMix(h)\n"
    else:
      result.add "  eidoHashScalar(value, int64(" & $numericWidth(typ) & "))\n"
    result.add "proc " & nativeMethodName(owner.sourceName, "equal") & "(a, b: " & t & "): bool =\n"
    if not supported:
      result.add "  " & message & "\n"
    elif typ.kind == etkString:
      result.add "  " & stringEqualName() & "(a, b)\n"
    else:
      result.add "  eidoEqualScalar(a, b)\n"
    result.add "\n"
