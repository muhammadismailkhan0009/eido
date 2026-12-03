import ../../../types/[model, numeric]
## Emits representation-neutral class construction and field helpers.
## Construction semantics are compiler-owned; storage acquisition is delegated to Eido memory policy.

import ../../../compile_time/model
import ../../../hir/declarations as hirDeclarations
import ../../../types/storage
import names
import type_emitter
import runtime_bindings

## Renders compile-time representation assertions for non-empty object payloads.
proc renderLayoutAssertions(classDecl: hirDeclarations.HirClass): string =
  if classDecl.fields.len == 0:
    return

  let sourceName = classDecl.sourceName
  let payloadType = classPayloadName(sourceName)
  let metadataPrefix = className(sourceName) & "_memory"
  result.add "static:\n"
  result.add "  doAssert int64(sizeof(" & payloadType & ")) == " &
    metadataPrefix & "_payload_size\n"
  result.add "  doAssert int64(alignof(" & payloadType & ")) == " &
    metadataPrefix & "_alignment\n\n"

## Renders storage acquisition for one class construction without selecting policy in the compiler.
proc renderAllocateProc(
  classDecl: hirDeclarations.HirClass,
  metadata: CompileTimeMemoryMetadata,
  runtimeBindings: RuntimeBindings
): string =
  let sourceName = classDecl.sourceName
  result.add "proc " & classAllocateName(sourceName) & "(): " &
    className(sourceName) & " =\n"

  if metadata.hasObjectLayout(sourceName):
    if runtimeBindings.objectAcquire.len == 0:
      raise newException(
        ValueError,
        "runtime policy did not bind object-construction storage acquisition"
      )
    let metadataPrefix = className(sourceName) & "_memory"
    result.add "  result = " & runtimeBindings.objectAcquire & "(\n"
    result.add "    " & metadataPrefix & "_payload_size,\n"
    result.add "    " & metadataPrefix & "_alignment,\n"
    result.add "    " & classMemoryTypeIdName(sourceName) & "\n"
    result.add "  )\n\n"
  else:
    result.add "  result = " & className(sourceName) & "()\n\n"

## Renders representation-neutral getters and setters for every source field.
proc renderFieldAccessors(
  classDecl: hirDeclarations.HirClass,
  metadata: CompileTimeMemoryMetadata,
  runtimeBindings: RuntimeBindings
): string =
  let runtimeBacked = metadata.hasObjectLayout(classDecl.sourceName)

  for field in classDecl.fields:
    var fieldOffset = int64(-1)
    var packed = false
    var bitOffset = 0'i64
    if runtimeBacked:
      for layout in metadata.types:
        if layout.className == classDecl.sourceName:
          for fieldInfo in layout.fields:
            if fieldInfo.fieldName == field.sourceName:
              fieldOffset = fieldInfo.offset
              packed = fieldInfo.packed
              bitOffset = fieldInfo.bitOffset
              break
    if runtimeBacked and fieldOffset < 0:
      raise newException(ValueError,
        "missing Eido layout offset for " & classDecl.sourceName & "." & field.sourceName)

    result.add "proc " & classFieldGetName(
      classDecl.sourceName,
      field.sourceName
    ) & "(source: " & className(classDecl.sourceName) & "): " &
      (if packed: "" else: "var ") &
      renderType(field.typ) & " =\n"

    if packed:
      result.add "  eidoReadLayoutBits[" & renderType(field.typ) & "](source, " & $bitOffset & ", " & $numericWidth(field.typ) & ")\n\n"
    elif runtimeBacked:
      result.add "  cast[ptr " & renderType(field.typ) &
        "](cast[uint](source) + uint(" & $fieldOffset & "))[]\n\n"
    else:
      result.add "  source." & fieldName(field.sourceName) & "\n\n"

    result.add "proc " & classFieldSetName(
      classDecl.sourceName,
      field.sourceName
    ) & "(source: " & className(classDecl.sourceName) &
      ", value: " & renderType(field.typ) & ") =\n"

    if packed:
      result.add "  eidoWriteLayoutBits[" & renderType(field.typ) & "](source, " & $bitOffset & ", " & $numericWidth(field.typ) & ", value)\n\n"
    elif runtimeBacked:
      result.add "  cast[ptr " & renderType(field.typ) &
        "](cast[uint](source) + uint(" & $fieldOffset & "))[] = value\n\n"
    else:
      result.add "  source." & fieldName(field.sourceName) & " = value\n\n"

## Renders backend invariant-depth helpers through the generic object runtime boundary.
proc renderInvariantDepthSupport(
  classDecl: hirDeclarations.HirClass,
  metadata: CompileTimeMemoryMetadata,
  runtimeBindings: RuntimeBindings
): string =
  if classDecl.invariants.len == 0:
    return

  let sourceType = className(classDecl.sourceName)
  let runtimeBacked = metadata.hasObjectLayout(classDecl.sourceName)
  let depthField = invariantEvaluationDepthFieldName()
  if runtimeBacked and (
      runtimeBindings.invariantEnter.len == 0 or
      runtimeBindings.invariantLeave.len == 0 or
      runtimeBindings.invariantClear.len == 0
  ):
    raise newException(
      ValueError,
      "runtime policy must bind invariant lifecycle events for classes with invariants"
    )

  result.add "proc " & classInvariantEnterName(classDecl.sourceName) &
    "(source: " & sourceType & ") =\n"
  if runtimeBacked:
    result.add "  " & runtimeBindings.invariantEnter & "(source)\n\n"
  else:
    result.add "  source." & depthField & " += 1\n\n"

  result.add "proc " & classInvariantLeaveName(classDecl.sourceName) &
    "(source: " & sourceType & ") =\n"
  if runtimeBacked:
    result.add "  " & runtimeBindings.invariantLeave & "(source)\n\n"
  else:
    result.add "  source." & depthField & " -= 1\n\n"

  result.add "proc " & classInvariantClearName(classDecl.sourceName) &
    "(source: " & sourceType & "): bool =\n"
  if runtimeBacked:
    result.add "  " & runtimeBindings.invariantClear & "(source)\n\n"
  else:
    result.add "  source." & depthField & " == 0\n\n"

## Renders the field-complete semantic constructor helper for one class.
proc renderConstructorProc(classDecl: hirDeclarations.HirClass): string =
  let sourceName = classDecl.sourceName
  result.add "proc " & classConstructorName(sourceName) & "("
  for index, field in classDecl.fields:
    if index > 0:
      result.add ", "
    result.add "arg_" & fieldName(field.sourceName) & ": " & renderType(field.typ)
  result.add "): " & className(sourceName) & " =\n"
  result.add "  result = " & classAllocateName(sourceName) & "()\n"
  for field in classDecl.fields:
    result.add "  " & classFieldSetName(sourceName, field.sourceName) &
      "(result, arg_" & fieldName(field.sourceName) & ")\n"
  if classDecl.fields.len == 0:
    result.add "  discard\n"
  result.add "\n"

## Initializes one concrete class at a caller-owned address; allocation remains
## entirely in Storage rather than the normal memory-policy constructor.
proc renderConstructorAtProc(classDecl: hirDeclarations.HirClass): string =
  let owner = classDecl.sourceName
  result.add "proc " & classConstructAtName(owner) & "(destination: " &
    className(owner)
  for field in classDecl.fields:
    result.add ", arg_" & fieldName(field.sourceName) & ": " &
      renderType(field.typ)
  result.add ") =\n"
  for field in classDecl.fields:
    result.add "  " & classFieldSetName(owner, field.sourceName) &
      "(destination, arg_" & fieldName(field.sourceName) & ")\n"
  if classDecl.fields.len == 0:
    result.add "  discard\n"
  result.add "\n"

## Renders all class runtime support from generic memory metadata.
proc renderClassRuntimeSupport*(
  classes: seq[hirDeclarations.HirClass],
  metadata: CompileTimeMemoryMetadata,
  runtimeBindings: RuntimeBindings
): string =
  for classDecl in classes:
    if classDecl.representation.kind == vrComposite:
      let carrier = representationCarrier(classDecl.representation)
      var offset = 0
      var constructor = "proc " & classConstructorName(classDecl.sourceName) & "("
      var body = ""
      for index, field in classDecl.fields:
        let fieldCarrier = renderType(field.typ)
        let width = numericWidth(field.typ)
        var selectedOffset = int64(offset)
        for layout in metadata.valueLayouts:
          if layout.className == classDecl.sourceName:
            for fieldLayout in layout.fields:
              if fieldLayout.fieldName == field.sourceName:
                selectedOffset = fieldLayout.bitOffset
        let arg = "arg_" & fieldName(field.sourceName)
        if index > 0: constructor.add ", "
        constructor.add arg & ": " & fieldCarrier
        body.add "  eidoWriteLayoutBits[" & fieldCarrier & "](cast[int64](addr result), " & $selectedOffset & ", " & $width & ", " & arg & ")\n"
        result.add "proc " & classFieldGetName(classDecl.sourceName, field.sourceName) & "(source: " & carrier & "): " & fieldCarrier & " =\n"
        result.add "  var local = source\n"
        result.add "  eidoReadLayoutBits[" & fieldCarrier & "](cast[int64](addr local), " & $selectedOffset & ", " & $width & ")\n\n"
        offset += width
      result.add constructor & "): " & carrier & " =\n" & body & "\n"
      continue
    if classDecl.representation.kind != vrNone or isConcreteStorageTypeName(classDecl.sourceName):
      continue

    if metadata.hasObjectLayout(classDecl.sourceName):
      result.add renderLayoutAssertions(classDecl)

    result.add renderAllocateProc(classDecl, metadata, runtimeBindings)
    result.add renderFieldAccessors(classDecl, metadata, runtimeBindings)
    result.add renderInvariantDepthSupport(classDecl, metadata, runtimeBindings)
    result.add renderConstructorProc(classDecl)
    if metadata.hasObjectLayout(classDecl.sourceName):
      result.add renderConstructorAtProc(classDecl)
