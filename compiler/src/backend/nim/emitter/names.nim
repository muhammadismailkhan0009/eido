## Creates collision-safe Nim identifiers from Eido semantic/source identities.

import std/strutils
import ../../../semantic/symbols/ids



## Encodes specialized generic nominal names into valid backend identifiers.
## Ordinary source identifiers remain unchanged for readable generated code.
proc nominalName(sourceName: string): string =
  if '<' in sourceName:
    result = "generic"
    for character in sourceName:
      result.add "_" & toHex(ord(character), 2)
    return

  var needsEncoding = false
  for character in sourceName:
    if not (character.isAlphaNumeric or character == '_'):
      needsEncoding = true
      break

  if not needsEncoding:
    return sourceName

  result = "nominal"
  for character in sourceName:
    result.add "_" & toHex(ord(character), 2)

## Builds a collision-safe Nim function name from semantic identity.
proc functionName*(id: FunctionId, sourceName: string): string =
  "eido_fn_" & $id.value & "_" & nominalName(sourceName)

## Returns the source-local ABI name from a module-canonical semantic identity.
## Native providers are SDK-facing and keep their declared names stable across consuming projects.
proc nativeLocalName(sourceName: string): string =
  var separator = -1
  var depth = 0
  for index, character in sourceName:
    if character == '<': inc depth
    elif character == '>': dec depth
    elif character == '.' and depth == 0: separator = index
  if separator < 0: sourceName else: sourceName[separator + 1 .. ^1]

## Builds the backend ABI symbol used by a top-level native Eido function.
## Example: platformWriteLine maps to eido_native_platformWriteLine in the native support module.
proc nativeFunctionName*(sourceName: string): string =
  "eido_native_" & nominalName(nativeLocalName(sourceName))

## Builds the backend ABI symbol used by a native Eido class method.
## Example: app.Console.writeLine still maps to eido_native_method_Console_writeLine.
proc nativeMethodName*(ownerName, sourceName: string): string =
  "eido_native_method_" & nominalName(nativeLocalName(ownerName)) & "_" & sourceName

## Builds the backend symbol for one compiler-backed Storage raw/representation operation.
proc storageMethodName*(ownerName, sourceName: string): string =
  "eido_storage_" & nominalName(ownerName) & "_" & sourceName


## Builds a collision-safe Nim method name from semantic identity and owner.
proc methodName*(
  id: MethodId,
  ownerName: string,
  sourceName: string
): string =
  "eido_method_" & $id.value & "_" & nominalName(ownerName) & "_" & sourceName

## Builds a collision-safe Nim local name from semantic identity.
proc localName*(id: LocalId, sourceName: string): string =
  "eido_local_" & $id.value & "_" & nominalName(sourceName)

## Builds the generated Nim name for one nominal Eido class.
proc className*(sourceName: string): string =
  "eido_class_" & nominalName(sourceName)

## Builds the generated Nim name for one Eido interface wrapper type.
proc interfaceName*(sourceName: string): string =
  "eido_interface_" & nominalName(sourceName)

## Builds the generated closure field for one interface method.
proc interfaceMethodFieldName*(interfaceSourceName, methodSourceName: string): string =
  "eido_iface_" & nominalName(interfaceSourceName) & "_" & methodSourceName

## Builds the concrete-class adapter used to create one interface value.
proc interfaceAdapterName*(classSourceName, interfaceSourceName: string): string =
  "eido_adapt_" & nominalName(classSourceName) & "_to_" &
    nominalName(interfaceSourceName)

## Builds the adapter used for an interface-extension upcast.
proc interfaceUpcastName*(sourceInterface, targetInterface: string): string =
  "eido_upcast_" & nominalName(sourceInterface) & "_to_" &
    nominalName(targetInterface)

## Builds the generated Nim copier name for one nominal Eido class.
proc classCopyName*(sourceName: string): string =
  "eido_copy_" & nominalName(sourceName)

## Builds the generated internal recursive copier name.
proc classCopyInternalName*(sourceName: string): string =
  "eido_copy_" & nominalName(sourceName) & "_internal"

## Builds the generated graph-copy memo begin wrapper name.
proc copyMemoBeginName*(): string =
  "eido_copy_memo_begin"

## Builds the generated graph-copy memo lookup wrapper name.
proc copyMemoLookupName*(): string =
  "eido_copy_memo_lookup"

## Builds the generated graph-copy memo insertion wrapper name.
proc copyMemoRememberName*(): string =
  "eido_copy_memo_remember"

## Builds the generated graph-copy memo end wrapper name.
proc copyMemoEndName*(): string =
  "eido_copy_memo_end"

## Builds the generated Nim name for one Eido class field.
proc fieldName*(sourceName: string): string =
  "eido_field_" & sourceName

## Builds the generated process-wide slot for one class-owned field.
proc classOwnedFieldName*(ownerName, sourceName: string): string =
  "eido_class_state_" & nominalName(ownerName) & "_" & sourceName

## Builds the generated runtime-metadata slot for one identity-valued class field.
proc classOwnedFieldMemoryValueName*(ownerName, sourceName: string): string =
  "eido_class_memory_value_" & nominalName(ownerName) & "_" & sourceName

## Builds the generated helper that releases a class-owned Storage value in place.
proc classOwnedFieldReleaseName*(ownerName, sourceName: string): string =
  "eido_class_state_release_" & nominalName(ownerName) & "_" & sourceName

## Builds the generated runtime invariant-checker name for one class.
proc classInvariantName*(sourceName: string): string =
  "eido_invariant_" & nominalName(sourceName)

## Builds the backend-only field used to suppress recursive invariant evaluation.
proc invariantEvaluationDepthFieldName*(): string =
  "eido_runtime_invariant_evaluation_depth"


## Builds the generated Nim payload type name for one runtime-backed Eido class.
proc classPayloadName*(sourceName: string): string =
  "eido_payload_" & nominalName(sourceName)

## Builds the generated blank-allocation helper for one runtime-backed Eido class.
proc classAllocateName*(sourceName: string): string =
  "eido_allocate_" & nominalName(sourceName)

## Builds the generated full constructor helper for one runtime-backed Eido class.
proc classConstructorName*(sourceName: string): string =
  "eido_construct_" & nominalName(sourceName)

## Initializes a class payload at an existing Storage-owned address.
proc classConstructAtName*(sourceName: string): string =
  "eido_construct_at_" & nominalName(sourceName)

## Deep-copies a class graph into an existing Storage-owned root payload.
proc classCopyIntoName*(sourceName: string): string =
  "eido_copy_into_" & nominalName(sourceName)

## Builds the generated generic memory-metadata type id constant for one class.
proc classMemoryTypeIdName*(sourceName: string): string =
  className(sourceName) & "_memory_type_id"

## Builds the generated runtime-backed interface payload type name.
proc interfacePayloadName*(sourceName: string): string =
  "eido_interface_payload_" & nominalName(sourceName)

## Builds the generated runtime-backed interface allocation helper.
proc interfaceAllocateName*(sourceName: string): string =
  "eido_interface_allocate_" & nominalName(sourceName)

## Builds the generic memory-metadata type id constant for one interface box.
proc interfaceMemoryTypeIdName*(sourceName: string): string =
  interfaceName(sourceName) & "_memory_type_id"

## Builds the generated interface method dispatcher wrapper.
proc interfaceDispatchName*(interfaceNameValue, methodNameValue: string): string =
  "eido_interface_dispatch_" & nominalName(interfaceNameValue) & "_" &
    methodNameValue

## Builds the generated class-to-interface method thunk.
proc interfaceThunkName*(
  classSourceName,
  interfaceSourceName,
  methodSourceName: string
): string =
  "eido_interface_thunk_" & nominalName(classSourceName) & "_" &
    nominalName(interfaceSourceName) & "_" & methodSourceName

## Builds the generated runtime-metadata slot variable for one identity-valued LocalId.
proc memoryValueSlotName*(id: LocalId): string =
  "eido_memory_value_" & $id.value


## Builds the representation-neutral generated getter for one class field.
proc classFieldGetName*(classSourceName, fieldSourceName: string): string =
  "eido_get_" & nominalName(classSourceName) & "_" & fieldSourceName

## Builds the representation-neutral generated setter for one class field.
proc classFieldSetName*(classSourceName, fieldSourceName: string): string =
  "eido_set_" & nominalName(classSourceName) & "_" & fieldSourceName

## Builds the generated invariant-depth enter helper.
proc classInvariantEnterName*(classSourceName: string): string =
  "eido_invariant_enter_" & nominalName(classSourceName)

## Builds the generated invariant-depth leave helper.
proc classInvariantLeaveName*(classSourceName: string): string =
  "eido_invariant_leave_" & nominalName(classSourceName)

## Builds the generated invariant-depth observation helper.
proc classInvariantClearName*(classSourceName: string): string =
  "eido_invariant_clear_" & nominalName(classSourceName)


## Builds the generated built-in String allocation wrapper name.
proc stringAllocateName*(): string = "eido_string_allocate"

## Builds the generated built-in String byte-write wrapper name.
proc stringWriteByteName*(): string = "eido_string_write_byte"

## Builds the generated built-in String length wrapper name.
proc stringLengthName*(): string = "eido_string_length"

## Builds the generated built-in String byte-read wrapper name.
proc stringByteAtName*(): string = "eido_string_byte_at"

## Builds the generated built-in String concatenation wrapper name.
proc stringConcatName*(): string = "eido_string_concat"

## Builds the generated built-in String equality wrapper name.
proc stringEqualName*(): string = "eido_string_equal"

## Builds the generated built-in String shutdown wrapper name.
proc stringShutdownName*(): string = "eido_string_shutdown"

## Builds the generated foreign-native-to-Eido String bridge name.
proc stringFromNativeName*(): string = "eido_string_from_native"

## Builds the generated Eido-to-foreign-native String bridge name.
proc stringToNativeName*(): string = "eido_string_to_native"

## Builds the generated source-literal-to-Eido String helper name.
proc stringLiteralName*(): string = "eido_string_literal"
