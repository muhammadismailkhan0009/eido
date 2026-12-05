## Defines resolved symbol records used during semantic analysis.

import ../../source/span
import ../../types/model
import ../../types/function_result
import ../../types/method_kind
import ids
import ../../frontend/ast/declarations as astDeclarations

type
  ClassValueProvenance* = enum
    cvpNotClass,
    cvpExisting,
    cvpDetached

  StorageValueProvenance* = enum
    svpNotStorage,
    svpBorrowed,
    svpOwned

  BindingKind* = enum
    bkReceiver,
    bkParameter,
    bkVariable,
    bkField

  LocalSymbol* = object
    name*: string
    typ*: EidoType
    span*: SourceSpan
    classValueProvenance*: ClassValueProvenance
    storageValueProvenance*: StorageValueProvenance
    storageBorrowOwner*: string
    storageReleased*: bool
    case kind*: BindingKind
    of bkReceiver, bkParameter, bkVariable:
      id*: LocalId
    of bkField:
      receiverId*: LocalId
      ownerType*: EidoType

  FunctionSymbol* = object
    id*: FunctionId
    name*: string
    isNative*: bool
    parameterTypes*: seq[EidoType]
    result*: FunctionResult
    storageResultProvenance*: StorageValueProvenance
    span*: SourceSpan

  MethodSymbol* = object
    behaviorName*: string
    id*: MethodId
    name*: string
    isNative*: bool
    kind*: MethodKind
    parameterTypes*: seq[EidoType]
    result*: FunctionResult
    storageResultProvenance*: StorageValueProvenance
    span*: SourceSpan

  ClassFieldSymbol* = object
    behaviorName*: string
    name*: string
    typ*: EidoType
    span*: SourceSpan

  ClassSymbol* = object
    behaviors*: seq[astDeclarations.BehaviorDecl]
    representation*: ValueRepresentation
    name*: string
    moduleName*: string
    typ*: EidoType
    implements*: seq[string]
    hasInvariant*: bool
    fields*: seq[ClassFieldSymbol]
    classFields*: seq[ClassFieldSymbol]
    methods*: seq[MethodSymbol]
    span*: SourceSpan
