## Materializes only the compiler-owned raw Storage<Byte> capability and the
## private representation bridges required by SDK Eido Storage<T> wrappers.

import ../../source/span
import ../../frontend/ast/[declarations, type_references]
import ../../types/storage

## Creates one synthetic compiler-backed method declaration.
proc storageMethod(
  span: SourceSpan,
  moduleName,
  name: string,
  parameters: seq[Parameter],
  resultRef: FunctionResultRef
): FunctionDecl =
  FunctionDecl(
    behaviorName: "memory",
    span: span,
    name: name,
    moduleName: moduleName,
    isNative: true,
    parameters: parameters,
    result: resultRef,
    requires: @[],
    ensures: @[],
    body: @[]
  )

## Builds the Int type reference used by synthetic Storage capability methods.
proc intType(span: SourceSpan): TypeRef =
  TypeRef(span: span, name: "Int", arguments: @[], isOptional: false)

## Builds one concrete Storage type reference for synthetic raw/bridge methods.
proc storageType(span: SourceSpan, name: string): TypeRef =
  TypeRef(span: span, name: name, arguments: @[], isOptional: false)

## Materializes the one compiler-provided Storage specialization: Storage<Byte>.
proc specializeRawStorageClass*(
  concreteName: string,
  elementType: TypeRef,
  moduleName: string = ""
): ClassDecl =
  let span = elementType.span
  let intRef = intType(span)
  let rawType = storageType(span, concreteName)

  proc makeMethod(
    name: string,
    parameters: seq[Parameter],
    resultRef: FunctionResultRef
  ): FunctionDecl =
    storageMethod(span, moduleName, name, parameters, resultRef)

  var methods = @[
    makeMethod(
      "allocate",
      @[Parameter(span: span, name: "allocations", typeRef: intRef)],
      FunctionResultRef(kind: frrSingle, typeRef: rawType)
    ),
    makeMethod(
      "allocateRaw",
      @[
        Parameter(span: span, name: "allocations", typeRef: intRef),
        Parameter(span: span, name: "bytesPerAllocation", typeRef: intRef)
      ],
      FunctionResultRef(kind: frrSingle, typeRef: rawType)
    ),
    makeMethod(
      "reserveAt",
      @[
        Parameter(span: span, name: "region", typeRef: rawType),
        Parameter(span: span, name: "address", typeRef: intRef),
        Parameter(span: span, name: "count", typeRef: intRef)
      ],
      FunctionResultRef(kind: frrSingle, typeRef: rawType)
    ),
    makeMethod(
      StorageInternalReserveAt,
      @[
        Parameter(span: span, name: "region", typeRef: rawType),
        Parameter(span: span, name: "address", typeRef: intRef),
        Parameter(span: span, name: "count", typeRef: intRef),
        Parameter(span: span, name: "stride", typeRef: intRef)
      ],
      FunctionResultRef(kind: frrSingle, typeRef: rawType)
    ),
    makeMethod(
      StorageInternalRebaseOwned,
      @[
        Parameter(span: span, name: "raw", typeRef: rawType),
        Parameter(span: span, name: "alignedAddress", typeRef: intRef),
        Parameter(span: span, name: "count", typeRef: intRef),
        Parameter(span: span, name: "stride", typeRef: intRef)
      ],
      FunctionResultRef(kind: frrSingle, typeRef: rawType)
    ),
    makeMethod(
      StorageInternalReleaseNativeAddress,
      @[Parameter(span: span, name: "startingAddress", typeRef: intRef)],
      FunctionResultRef(kind: frrNone)
    ),
    makeMethod(
      "borrowAddress",
      @[
        Parameter(span: span, name: "startingAddress", typeRef: intRef),
        Parameter(span: span, name: "allocations", typeRef: intRef),
        Parameter(span: span, name: "bytesPerAllocation", typeRef: intRef)
      ],
      FunctionResultRef(kind: frrSingle, typeRef: rawType)
    ),
    makeMethod(
      "view",
      @[
        Parameter(span: span, name: "storage", typeRef: rawType),
        Parameter(span: span, name: "start", typeRef: intRef)
      ],
      FunctionResultRef(kind: frrSingle, typeRef: rawType)
    ),
    makeMethod(
      "viewAt",
      @[
        Parameter(span: span, name: "storage", typeRef: rawType),
        Parameter(span: span, name: "byteOffset", typeRef: intRef)
      ],
      FunctionResultRef(kind: frrSingle, typeRef: rawType)
    ),
    makeMethod(
      "slice",
      @[
        Parameter(span: span, name: "storage", typeRef: rawType),
        Parameter(span: span, name: "start", typeRef: intRef),
        Parameter(span: span, name: "count", typeRef: intRef)
      ],
      FunctionResultRef(kind: frrSingle, typeRef: rawType)
    ),
    makeMethod(
      "capacity",
      @[Parameter(span: span, name: "storage", typeRef: rawType)],
      FunctionResultRef(kind: frrSingle, typeRef: intRef)
    ),
    makeMethod(
      "strideBytes",
      @[Parameter(span: span, name: "storage", typeRef: rawType)],
      FunctionResultRef(kind: frrSingle, typeRef: intRef)
    ),
    makeMethod(
      "address",
      @[Parameter(span: span, name: "storage", typeRef: rawType)],
      FunctionResultRef(kind: frrSingle, typeRef: intRef)
    ),
    makeMethod(
      "read",
      @[
        Parameter(span: span, name: "storage", typeRef: rawType),
        Parameter(span: span, name: "index", typeRef: intRef)
      ],
      FunctionResultRef(kind: frrSingle, typeRef: elementType)
    ),
    makeMethod(
      "write",
      @[
        Parameter(span: span, name: "storage", typeRef: rawType),
        Parameter(span: span, name: "index", typeRef: intRef),
        Parameter(span: span, name: "value", typeRef: elementType)
      ],
      FunctionResultRef(kind: frrNone)
    ),
    makeMethod(
      "release",
      @[Parameter(span: span, name: "storage", typeRef: rawType)],
      FunctionResultRef(kind: frrNone)
    ),
    makeMethod("size", @[], FunctionResultRef(kind: frrSingle, typeRef: intRef)),
    makeMethod("alignment", @[], FunctionResultRef(kind: frrSingle, typeRef: intRef))
  ]

  let boolRef = TypeRef(span: span, name: "Bool")
  template arg(n: string, t: TypeRef): Parameter =
    Parameter(span: span, name: n, typeRef: t)
  template single(t: TypeRef): FunctionResultRef =
    FunctionResultRef(kind: frrSingle, typeRef: t)
  let noResult = FunctionResultRef(kind: frrNone)
  methods.add makeMethod("allocatePacked", @[arg("count", intRef)], single(rawType))
  methods.add makeMethod("viewBits", @[arg("raw", rawType), arg("offset", intRef), arg("count", intRef), arg("stride", intRef)], single(rawType))
  methods.add makeMethod("bitSize", @[], single(intRef))
  methods.add makeMethod("allocateBits", @[arg("bitCount", intRef)], single(rawType))
  methods.add makeMethod("capacityBits", @[arg("storage", rawType)], single(intRef))
  methods.add makeMethod("strideBits", @[arg("storage", rawType)], single(intRef))
  methods.add makeMethod("readBit", @[arg("storage", rawType), arg("offset", intRef)], single(boolRef))
  methods.add makeMethod("writeBit", @[arg("storage", rawType), arg("offset", intRef), arg("value", boolRef)], noResult)
  methods.add makeMethod("readBits", @[arg("storage", rawType), arg("offset", intRef), arg("count", intRef)], single(intRef))
  methods.add makeMethod("writeBits", @[arg("storage", rawType), arg("offset", intRef), arg("count", intRef), arg("value", intRef)], noResult)
  methods.add makeMethod("fillBits", @[arg("storage", rawType), arg("offset", intRef), arg("count", intRef), arg("value", boolRef)], noResult)
  methods.add makeMethod("copyBits", @[arg("source", rawType), arg("sourceOffset", intRef), arg("destination", rawType), arg("destinationOffset", intRef), arg("count", intRef)], noResult)


  ClassDecl(
    behaviors: @[BehaviorDecl(span: span, name: "memory")],
    span: span,
    name: concreteName,
    moduleName: moduleName,
    typeParameters: @[],
    implements: @[],
    fields: @[],
    invariants: @[],
    methods: methods
  )

## Adds compiler-private representation bridges to one SDK Eido Storage<T>
## specialization. Public Storage behavior remains in ordinary Eido methods.
proc addTypedStorageBridges*(
  source: var ClassDecl,
  elementType: TypeRef,
  rawConcreteName: string
) =
  let span = elementType.span
  let intRef = intType(span)
  let typedRef = storageType(span, source.name)
  let rawRef = storageType(span, rawConcreteName)

  template arg(n: string, t: TypeRef): Parameter =
    Parameter(span: span, name: n, typeRef: t)
  template single(t: TypeRef): FunctionResultRef =
    FunctionResultRef(kind: frrSingle, typeRef: t)
  source.methods.add storageMethod(span, source.moduleName, "allocatePacked",
    @[arg("count", intRef)], single(typedRef))
  source.methods.add storageMethod(span, source.moduleName, "viewBits",
    @[arg("raw", rawRef), arg("offset", intRef), arg("count", intRef), arg("stride", intRef)], single(typedRef))
  source.methods.add storageMethod(span, source.moduleName, "bitSize", @[], single(intRef))


  source.methods.add storageMethod(
    span,
    source.moduleName,
    StorageInternalFromRaw,
    @[Parameter(span: span, name: "storage", typeRef: rawRef)],
    FunctionResultRef(kind: frrSingle, typeRef: typedRef)
  )
  source.methods.add storageMethod(
    span,
    source.moduleName,
    StorageInternalRaw,
    @[Parameter(span: span, name: "storage", typeRef: typedRef)],
    FunctionResultRef(kind: frrSingle, typeRef: rawRef)
  )
  source.methods.add storageMethod(
    span,
    source.moduleName,
    StorageInternalRead,
    @[
      Parameter(span: span, name: "storage", typeRef: typedRef),
      Parameter(span: span, name: "index", typeRef: intRef)
    ],
    FunctionResultRef(kind: frrSingle, typeRef: elementType)
  )
  source.methods.add storageMethod(
    span,
    source.moduleName,
    StorageInternalWrite,
    @[
      Parameter(span: span, name: "storage", typeRef: typedRef),
      Parameter(span: span, name: "index", typeRef: intRef),
      Parameter(span: span, name: "value", typeRef: elementType)
    ],
    FunctionResultRef(kind: frrNone)
  )
