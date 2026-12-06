## Backend-local lowering of integer representation semantics through C23
## bit-precise types. No named Eido integer is special-cased here.
import std/sets
import ../../../types/model
import ../../../hir/declarations
import type_emitter

## Names the backend helper for a defined-value arithmetic operation.
proc valueArithmeticName*(typ: EidoType, operation: string): string =
  "eido_value_" & (if typ.representation.kind == vrSigned: "s" else: "u") &
    $typ.representation.width & "_" & operation

## Emits backend support for declared value representations.
proc renderRepresentationSupport*(classes: seq[HirClass]): string =
  var emitted = initHashSet[string]()
  for cls in classes:
    let rep = cls.representation
    if rep.kind notin {vrSigned, vrUnsigned}: continue
    let typ = definedValueType(cls.sourceName, rep)
    let key = valueArithmeticName(typ, "")
    if key in emitted: continue
    emitted.incl key
    let carrier = representationCarrier(rep)
    let cCarrier = (if rep.kind == vrSigned: "int" else: "uint") &
      $(valueCarrierBytes(rep) * 8) & "_t"
    let bitType = key & "type"
    var cCode = "#include <stdint.h>\n" &
      "#if !defined(__BITINT_MAXWIDTH__) || __BITINT_MAXWIDTH__ < " & $rep.width & "\n" &
      "#error Eido backend: C compiler does not support requested bit-precise integer width\n#endif\n" &
      "typedef " & (if rep.kind == vrSigned: "signed" else: "unsigned") &
      " _BitInt(" & $rep.width & ") " & bitType & ";\n"
    var procs = ""
    for operation in ["add", "sub", "mul", "div"]:
      let procName = valueArithmeticName(typ, operation)
      let cName = procName & "_c"
      cCode.add "static unsigned char " & cName & "(" & cCarrier & " a, " & cCarrier &
        " b, " & cCarrier & " *out) {\n" &
        "  " & bitType & " x = (" & bitType & ")a, y = (" & bitType & ")b, r;\n"
      if operation == "div":
        cCode.add "  if (y == 0) return 0;\n"
        if rep.kind == vrSigned:
          cCode.add "  if (y == -1 && __builtin_sub_overflow((" & bitType & ")0, x, &r)) return 0;\n"
        cCode.add "  r = x / y;\n"
      else:
        cCode.add "  if (__builtin_" & operation & "_overflow(x, y, &r)) return 0;\n"
      cCode.add "  *out = (" & cCarrier & ")r; return 1;\n}\n"
      procs.add "proc " & cName & "(a, b: " & carrier & ", output: ptr " & carrier &
        "): uint8 {.importc, nodecl.}\n"
      procs.add "proc " & procName & "(a, b: " & carrier & "): " & carrier & " {.inline.} =\n" &
        "  if " & cName & "(a, b, addr result) == 0:\n" &
        "    raise newException(ValueError, \"Eido checked representation arithmetic failed\")\n"
    result.add "{.emit: \"\"\"" & cCode & "\"\"\".}\n" & procs & "\n"
