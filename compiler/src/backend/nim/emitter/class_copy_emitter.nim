## Generates detached graph copiers for nominal classes.
## Graph topology is compiler semantics; memo storage belongs to hidden Eido runtime code.

import ../../../compile_time/model
import ../../../hir/declarations as hirDeclarations
import ../../../types/model
import ../../../types/storage
import names

## Renders one class value as the generic integer identity consumed by copy memo runtime.
proc renderCopyIdentity(
  value: string,
  classSourceName: string,
  plan: CompileTimeMemoryMetadata
): string =
  if plan.hasObjectLayout(classSourceName):
    value
  else:
    "int64(cast[uint](" & value & "))"

## Renders one memoized integer identity back to the active class representation.
proc renderCopiedIdentity(
  identity: string,
  classSourceName: string,
  plan: CompileTimeMemoryMetadata
): string =
  if plan.hasObjectLayout(classSourceName):
    identity
  else:
    "cast[" & className(classSourceName) & "](uint(" & identity & "))"

## Renders forward declarations so recursive class graphs can call peer copiers.
proc renderCopyDeclarations(classes: seq[hirDeclarations.HirClass]): string =
  for classDecl in classes:
    let sourceType = className(classDecl.sourceName)
    result.add "proc " & classCopyInternalName(classDecl.sourceName) &
      "(memo: int64, source: " & sourceType & "): " & sourceType & "\n"
    result.add "proc " & classCopyName(classDecl.sourceName) &
      "(source: " & sourceType & "): " & sourceType & "\n"
  result.add "\n"

## Renders one memoized recursive copier body.
proc renderInternalCopier(
  classDecl: hirDeclarations.HirClass,
  plan: CompileTimeMemoryMetadata
): string =
  let sourceType = className(classDecl.sourceName)
  result.add "proc " & classCopyInternalName(classDecl.sourceName) &
    "(memo: int64, source: " & sourceType & "): " & sourceType & " =\n"
  if plan.hasObjectLayout(classDecl.sourceName):
    result.add "  if not eidoMemoryPresent(source):\n"
    result.add "    return default(" & sourceType & ")\n"
  else:
    result.add "  if source.isNil:\n"
    result.add "    return nil\n"

  let sourceIdentity = renderCopyIdentity(
    "source", classDecl.sourceName, plan
  )
  result.add "  let eido_copy_existing = " & copyMemoLookupName() &
    "(memo, " & sourceIdentity & ")\n"
  result.add "  if eido_copy_existing != int64(0):\n"
  result.add "    return " & renderCopiedIdentity(
    "eido_copy_existing", classDecl.sourceName, plan
  ) & "\n"

  result.add "  result = " & classAllocateName(classDecl.sourceName) & "()\n"
  result.add "  " & copyMemoRememberName() & "(memo, " & sourceIdentity & ", " &
    renderCopyIdentity("result", classDecl.sourceName, plan) & ")\n"

  for field in classDecl.fields:
    let getter = classFieldGetName(classDecl.sourceName, field.sourceName)
    let setter = classFieldSetName(classDecl.sourceName, field.sourceName)
    let sourceValue = getter & "(source)"

    if field.typ.kind == etkClass and
        isConcreteStorageTypeName(field.typ.className):
      result.add "  " & setter & "(result, " & sourceValue & ")\n"
    elif field.typ.kind == etkClass:
      if plan.hasObjectLayout(classDecl.sourceName):
        result.add "  if eidoMemoryPresent(" & sourceValue & "):\n"
        result.add "    " & setter & "(result, " &
          classCopyInternalName(field.typ.className) &
          "(memo, " & sourceValue & "))\n"
        result.add "  else:\n"
        result.add "    " & setter & "(result, default(" &
          className(field.typ.className) & "))\n"
      elif field.typ.isOptional:
        result.add "  if isSome(" & sourceValue & "):\n"
        result.add "    " & setter & "(result, some(" &
          classCopyInternalName(field.typ.className) &
          "(memo, get(" & sourceValue & "))))\n"
        result.add "  else:\n"
        result.add "    " & setter & "(result, none(" &
          className(field.typ.className) & "))\n"
      else:
        result.add "  " & setter & "(result, " &
          classCopyInternalName(field.typ.className) &
          "(memo, " & sourceValue & "))\n"
    else:
      result.add "  " & setter & "(result, " & sourceValue & ")\n"
  result.add "\n"

## Renders the public copy entry point around one explicitly owned memo lifetime.
proc renderPublicCopier(
  classDecl: hirDeclarations.HirClass
): string =
  let sourceType = className(classDecl.sourceName)
  result.add "proc " & classCopyName(classDecl.sourceName) &
    "(source: " & sourceType & "): " & sourceType & " =\n"
  result.add "  let memo = " & copyMemoBeginName() & "()\n"
  result.add "  defer: " & copyMemoEndName() & "(memo)\n"
  result.add "  result = " & classCopyInternalName(classDecl.sourceName) &
    "(memo, source)\n"
  result.add "\n"

## Copies an existing class graph into a Storage-owned root without
## allocating a second root payload. Nested referenced objects follow the
## existing explicit graph-copy semantics and memoized cycle handling.
proc renderCopyInto(classDecl: hirDeclarations.HirClass): string =
  let owner = classDecl.sourceName
  let sourceType = className(owner)
  result.add "proc " & classCopyIntoName(owner) & "(destination, source: " &
    sourceType & ") =\n"
  result.add "  if source == int64(0):\n"
  result.add "    raise newException(ValueError, \"cannot copy absent class into Storage\")\n"
  result.add "  if destination == source:\n"
  result.add "    raise newException(ValueError, \"inline Storage copy source and destination cannot be the same object\")\n"
  result.add "  let memo = " & copyMemoBeginName() & "()\n"
  result.add "  defer: " & copyMemoEndName() & "(memo)\n"
  result.add "  " & copyMemoRememberName() & "(memo, source, destination)\n"

  for field in classDecl.fields:
    let getter = classFieldGetName(owner, field.sourceName)
    let setter = classFieldSetName(owner, field.sourceName)
    let fieldValue = getter & "(source)"
    if field.typ.kind == etkClass and
        not isConcreteStorageTypeName(field.typ.className):
      result.add "  if eidoMemoryPresent(" & fieldValue & "):\n"
      result.add "    " & setter & "(destination, " &
        classCopyInternalName(field.typ.className) & "(memo, " & fieldValue & "))\n"
      result.add "  else:\n"
      result.add "    " & setter & "(destination, default(" &
        className(field.typ.className) & "))\n"
    else:
      result.add "  " & setter & "(destination, " & fieldValue & ")\n"

  result.add "\n"

## Renders all copy support needed by the program's nominal classes.
proc renderClassCopiers*(
  classes: seq[hirDeclarations.HirClass],
  plan: CompileTimeMemoryMetadata = CompileTimeMemoryMetadata()
): string =
  var copyableClasses: seq[hirDeclarations.HirClass]
  for classDecl in classes:
    if classDecl.representation.kind == vrNone and not isConcreteStorageTypeName(classDecl.sourceName):
      copyableClasses.add classDecl

  if copyableClasses.len == 0:
    return ""

  result.add renderCopyDeclarations(copyableClasses)
  for classDecl in copyableClasses:
    result.add renderInternalCopier(classDecl, plan)
  for classDecl in copyableClasses:
    result.add renderPublicCopier(classDecl)
  for classDecl in copyableClasses:
    if plan.hasObjectLayout(classDecl.sourceName):
      result.add renderCopyInto(classDecl)
