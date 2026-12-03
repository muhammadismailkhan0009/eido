## Renders Eido nominal layouts for the Nim backend.
## Runtime-backed classes/interfaces use direct int64 identity handles plus
## explicit payload objects; declarations without object-runtime metadata retain
## the bootstrap backend representation.

import ../../../compile_time/model
import ../../../hir/declarations as hirDeclarations
import ../../../types/function_result
import ../../../types/model
import ../../../types/storage
import names
import type_emitter
import storage_support

## Renders one runtime-backed interface method-pointer type.
proc renderRuntimeInterfaceMethodType(
  methodDecl: hirDeclarations.HirInterfaceMethod
): string =
  result = "proc(receiver: int64"
  for index, parameterType in methodDecl.parameterTypes:
    result.add ", arg" & $index & ": " & renderType(parameterType)
  result.add ")"
  if methodDecl.result.kind == frSingle:
    result.add ": " & renderType(methodDecl.result.typ)
  result.add " {.nimcall.}"

## Renders one bootstrap closure method type when no object runtime is selected.
proc renderBootstrapInterfaceMethodType(
  methodDecl: hirDeclarations.HirInterfaceMethod
): string =
  result = "proc("
  for index, parameterType in methodDecl.parameterTypes:
    if index > 0:
      result.add ", "
    result.add "arg" & $index & ": " & renderType(parameterType)
  result.add ")"
  if methodDecl.result.kind == frSingle:
    result.add ": " & renderType(methodDecl.result.typ)
  result.add " {.closure.}"

## Renders interfaces and classes together so nominal references remain order-independent.
proc renderNominalTypes*(
  interfaces: seq[hirDeclarations.HirInterface],
  classes: seq[hirDeclarations.HirClass],
  plan: CompileTimeMemoryMetadata = CompileTimeMemoryMetadata()
): string =
  if interfaces.len == 0 and classes.len == 0:
    return ""

  let runtimeBackedObjects = plan.types.len > 0
  result.add "type\n"

  # First declare stable nominal handle names.
  for interfaceDecl in interfaces:
    if runtimeBackedObjects:
      result.add "  " & interfaceName(interfaceDecl.sourceName) &
        " = int64\n"
    else:
      result.add "  " & interfaceName(interfaceDecl.sourceName) &
        " = ref object\n"
      if interfaceDecl.methods.len == 0:
        result.add "    discard\n"
      else:
        for methodDecl in interfaceDecl.methods:
          result.add "    " & interfaceMethodFieldName(
            interfaceDecl.sourceName,
            methodDecl.sourceName
          ) & ": " & renderBootstrapInterfaceMethodType(methodDecl) & "\n"

  for classDecl in classes:
    if classDecl.representation.kind != vrNone:
      result.add "  " & className(classDecl.sourceName) & " = " & representationCarrier(classDecl.representation) & "\n"
    elif isConcreteStorageTypeName(classDecl.sourceName):
      let element = storageElementType(classDecl)
      let physicalType =
        if element.kind == etkClass and
            not isConcreteStorageTypeName(element.className) and
            plan.hasObjectLayout(element.className):
          classPayloadName(element.className)
        else:
          renderType(element)
      result.add "  " & className(classDecl.sourceName) & " = EidoStorage[" &
        physicalType & "]\n"
    elif plan.hasObjectLayout(classDecl.sourceName):
      result.add "  " & className(classDecl.sourceName) &
        " = int64\n"
    else:
      result.add "  " & className(classDecl.sourceName) & " = ref object\n"
      if classDecl.invariants.len > 0:
        result.add "    " & invariantEvaluationDepthFieldName() & ": int\n"
      if classDecl.fields.len == 0 and classDecl.invariants.len == 0:
        result.add "    discard\n"
      else:
        for field in classDecl.fields:
          result.add "    " & fieldName(field.sourceName) &
            ": " & renderType(field.typ) & "\n"

  # Eido owns class placement. Nim only carries opaque, sized/aligned bytes
  # for Storage<Class> slot stride and bulk copying; no Nim field can influence
  # offsets of actual class data.
  for classDecl in classes:
    if not plan.hasObjectLayout(classDecl.sourceName):
      continue

    var found = false
    var size = int64(0)
    var alignment = int64(1)
    for layout in plan.types:
      if layout.className == classDecl.sourceName:
        found = true
        size = layout.size
        alignment = layout.alignment
        break
    if not found:
      raise newException(ValueError, "missing physical layout for " & classDecl.sourceName)

    result.add "  " & classPayloadName(classDecl.sourceName) & " = object\n"
    result.add "    bytes {.align: " & $alignment & ".}: array[" &
      $max(1'i64, size) & ", byte]\n"

  # Runtime-backed interface boxes carry one receiver identity plus method pointers.
  # The receiver occupies the first payload field and is described through generic metadata.
  if runtimeBackedObjects:
    for interfaceDecl in interfaces:
      result.add "  " & interfacePayloadName(interfaceDecl.sourceName) &
        " = object\n"
      result.add "    eido_receiver: int64\n"
      for methodDecl in interfaceDecl.methods:
        result.add "    " & interfaceMethodFieldName(
          interfaceDecl.sourceName,
          methodDecl.sourceName
        ) & ": " & renderRuntimeInterfaceMethodType(methodDecl) & "\n"

  result.add "\n"
