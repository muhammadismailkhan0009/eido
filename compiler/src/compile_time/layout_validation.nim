## Validates Eido class layouts before any backend receives raw offsets.
## All named alternatives are validated before selection can be applied.

import ../hir/program as hirProgram
import ../hir/declarations as hirDeclarations
import ../types/[model, numeric]
import ../types/storage
import ../source/span
import target_storage_layout
import model

## Counts ordinary class declarations that receive generic object-layout metadata.
proc expectedClassLayouts(program: hirProgram.HirProgram): int =
  for classDecl in program.classes:
    if classDecl.representation.kind in {vrNone, vrComposite} and not isConcreteStorageTypeName(classDecl.sourceName) and
        not isSdkStorageUtilityClass(classDecl.sourceName, classDecl.span) and
        not classDecl.span.isHiddenRuntime:
      inc result

## Validates the exact physical mapping, not only record counts and sizes.
## This is the trust boundary before generated direct pointer operations.
proc validateTypeLayout(
  program: hirProgram.HirProgram,
  layout: CompileTimeTypeMetadata,
  label: string
) =
  var found = false
  var sourceClass: hirDeclarations.HirClass
  for classDecl in program.classes:
    if classDecl.sourceName == layout.className:
      sourceClass = classDecl
      found = true
      break
  if not found:
    raise newException(ValueError, label & ": unknown class '" & layout.className & "'")
  if layout.size <= 0 or layout.alignment <= 0 or
      (layout.alignment and (layout.alignment - 1)) != 0 or
      layout.size mod layout.alignment != 0:
    raise newException(ValueError, label & ": invalid size or alignment")
  if layout.fields.len != sourceClass.fields.len:
    raise newException(ValueError,
      label & ": must place every instance field exactly once")

  # Value layouts are physical permutations of the canonical dense bit
  # representation. They cannot change its width or standalone alignment.
  if sourceClass.representation.kind == vrComposite:
    if layout.size != int64(valueCarrierBytes(sourceClass.representation)) or layout.alignment != 1:
      raise newException(ValueError, label & ": inline value layout must retain fixed width and alignment")
    for field in layout.fields:
      if not field.packed:
        raise newException(ValueError, label & ": inline value layout requires fieldBits placement")
      for declared in sourceClass.fields:
        if declared.sourceName == field.fieldName and
            (field.bitOffset < 0 or field.bitOffset > int64(sourceClass.representation.width - numericWidth(declared.typ))):
          raise newException(ValueError, label & ": inline field exceeds logical representation")
  for field in layout.fields:
    var matched = false
    var fieldType: EidoType
    for declared in sourceClass.fields:
      if declared.sourceName == field.fieldName:
        matched = true
        fieldType = declared.typ
        break
    if not matched:
      raise newException(ValueError,
        label & ": unknown field '" & field.fieldName & "'")

    let requirements = storageLayoutOf(fieldType)
    if layout.size > high(int64) div 8:
      raise newException(ValueError, label & ": layout too large")
    if field.packed:
      let width = int64(numericWidth(fieldType))
      if width <= 0 or fieldType.isOptional or field.containsIdentity or
          field.bitOffset < 0 or field.bitOffset > layout.size * 8 - width:
        raise newException(ValueError, label & ": invalid bit placement for '" & field.fieldName & "'")
    elif field.offset < 0 or
        field.offset > high(int64) - requirements.size or
        field.offset mod requirements.alignment != 0 or
        field.offset + requirements.size > layout.size or
        requirements.alignment > layout.alignment:
      raise newException(ValueError,
        label & ": invalid placement for '" & field.fieldName & "'")
    let start = if field.packed: field.bitOffset else: field.offset * 8
    let extent = if field.packed: int64(numericWidth(fieldType)) else: requirements.size * 8

    for other in layout.fields:
      if other.fieldName == field.fieldName:
        continue
      var otherFound = false
      var otherType: EidoType
      for declared in sourceClass.fields:
        if declared.sourceName == other.fieldName:
          otherFound = true
          otherType = declared.typ
          break
      if not otherFound:
        raise newException(ValueError, label & ": unknown field '" & other.fieldName & "'")
      if other.offset < 0 or other.offset > layout.size: continue
      let otherStart = if other.packed: other.bitOffset else: other.offset * 8
      let otherExtent = if other.packed: int64(numericWidth(otherType)) else: storageLayoutOf(otherType).size * 8
      if otherStart >= 0 and otherExtent > 0 and
          otherStart <= high(int64)-otherExtent and
          start < otherStart + otherExtent and otherStart < start + extent:
        raise newException(ValueError,
          label & ": overlapping fields '" & field.fieldName & "' and '" &
            other.fieldName & "'")

  for declared in sourceClass.fields:
    var occurrences = 0
    for field in layout.fields:
      if field.fieldName == declared.sourceName:
        inc occurrences
    if occurrences != 1:
      raise newException(ValueError,
        label & ": field '" & declared.sourceName & "' must appear exactly once")

## Verifies default layouts and all unselected named alternatives.
proc validateMetadata*(
  program: hirProgram.HirProgram,
  metadata: CompileTimeMemoryMetadata
) =
  if metadata.types.len != expectedClassLayouts(program):
    raise newException(ValueError,
      "memory metadata did not return one layout per ordinary class")

  for typeMetadata in metadata.types:
    validateTypeLayout(program, typeMetadata, "default layout")

  if metadata.namedLayouts.len != program.layouts.len:
    raise newException(ValueError,
      "memory metadata did not return every named layout")

  for named in metadata.namedLayouts:
    validateTypeLayout(program, named.layout, "layout '" & named.name & "'")
