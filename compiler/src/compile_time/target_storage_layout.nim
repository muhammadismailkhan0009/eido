## Supplies target-storage facts to compiler-standard compile-time Eido phases.
## The current Nim backend targets the compiler host; this module is the single place
## that must become target-parameterized when explicit cross-target builds are added.

import std/options
import ../types/[model, storage]
import ../../../stdlib/native/nim/eido_storage

type
  StorageLayout* = object
    size*: int64
    alignment*: int64

template requiredLayout(T: typedesc): StorageLayout =
  StorageLayout(size: int64(sizeof(T)), alignment: int64(alignof(T)))

template optionalLayout(T: typedesc): StorageLayout =
  StorageLayout(
    size: int64(sizeof(Option[T])),
    alignment: int64(alignof(Option[T]))
  )

## Returns the physical Storage representation of one semantic value type.
## Class and interface values are references; Storage<T> is its allocation-free descriptor.
proc storageLayoutOf*(typ: EidoType): StorageLayout =
  let optional = typ.isOptional

  case typ.kind
  of etkPrimitive:
    case typ.primitive
    of ptBool:
      if optional: optionalLayout(bool) else: requiredLayout(bool)
    of ptByte:
      if optional: optionalLayout(int8) else: requiredLayout(int8)
    of ptShort:
      if optional: optionalLayout(int16) else: requiredLayout(int16)
    of ptInt:
      if optional: optionalLayout(int64) else: requiredLayout(int64)
    of ptFloat:
      if optional: optionalLayout(float64) else: requiredLayout(float64)
    of ptChar:
      if optional: optionalLayout(uint16) else: requiredLayout(uint16)

    of ptDefined:
      let rep = typ.representation
      let bytes = valueCarrierBytes(rep)
      if rep.kind == vrComposite:
        StorageLayout(size: int64(bytes + ord(optional)), alignment: 1)
      elif rep.kind == vrBoolean:
        if optional: optionalLayout(bool) else: requiredLayout(bool)
      elif rep.kind == vrFloat:
        if rep.width == 32:
          if optional: optionalLayout(float32) else: requiredLayout(float32)
        else:
          if optional: optionalLayout(float64) else: requiredLayout(float64)
      else:
        case bytes
        of 1:
          if optional: optionalLayout(uint8) else: requiredLayout(uint8)
        of 2:
          if optional: optionalLayout(uint16) else: requiredLayout(uint16)
        of 4:
          if optional: optionalLayout(uint32) else: requiredLayout(uint32)
        of 8:
          if optional: optionalLayout(uint64) else: requiredLayout(uint64)
        else:
          StorageLayout(size: int64(bytes + ord(optional)), alignment: 1)

  of etkFunction:
    if optional: optionalLayout(int64) else: requiredLayout(int64)

  of etkString:
    if optional: optionalLayout(int64) else: requiredLayout(int64)

  of etkClass:
    if isConcreteStorageTypeName(typ.className):
      if optional:
        optionalLayout(EidoStorage[int8])
      else:
        requiredLayout(EidoStorage[int8])
    else:
      # Class identity values, including optional absence, use one-pointer backend handles.
      requiredLayout(pointer)

  of etkInterface:
    # Interface identity values, including optional absence, use one-pointer backend handles.
    requiredLayout(pointer)
