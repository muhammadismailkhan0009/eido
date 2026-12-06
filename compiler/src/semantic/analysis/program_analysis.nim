## Runs program-level semantic analysis in dependency-safe declaration passes.
## Interfaces and classes establish nominal identities before any signature or body is resolved.

import std/strutils
import ../../diagnostics/[codes, errors]
import ../../frontend/ast/declarations as astDeclarations
import ../../frontend/ast/program as astProgram
import ../../hir/declarations
import ../../hir/program as hirProgram
import ../../project/model
import ../../types/model
import ../../types/function_result
import ../../types/method_kind
import ../../types/[storage, numeric]
import ../effects/inference
import ../effects/contract_validation
import ../symbols/ids
import ../generics/class_specialization
import type_resolution
import ../symbols/model
import ../symbols/nominals
import ../symbols/functions
import class_analysis
import representation_analysis
import layout_analysis
import layout_selection_analysis
import interface_analysis
import method_classification
import method_analysis
import function_analysis
import storage_result_provenance
import storage_static_reservations
import flow_lowering
import ../../frontend/ast/type_references

## Rejects unsupported nominal/optional values at the initial native ABI boundary.
proc validateNativeSignature(
  sourceFunction: astDeclarations.FunctionDecl,
  parameterTypes: seq[EidoType],
  functionResult: FunctionResult,
  typedWorkerEntry: bool = false,
  typedRuntimeIdentity: bool = false,
  typedTaskValue: bool = false,
  typedTaskRunner: bool = false
) =
  if typedTaskRunner:
    var valid = parameterTypes.len == 1
    if valid:
      case sourceFunction.name
      of "runDirect":
        valid = parameterTypes[0].kind == etkInterface and not parameterTypes[0].isOptional and
          parameterTypes[0].interfaceName.startsWith("eido.stdlib.concurrency.TaskBody<") and
          functionResult.kind == frSingle and functionResult.typ.kind == etkClass and
          not functionResult.typ.isOptional and
          functionResult.typ.className.startsWith("eido.stdlib.concurrency.TaskResult<")
      of "begin", "canSuspend":
        valid = parameterTypes[0].kind == etkInterface and not parameterTypes[0].isOptional and
          parameterTypes[0].interfaceName.startsWith("eido.stdlib.concurrency.TaskBody<") and
          functionResult.kind == frSingle and
          functionResult.typ == (if sourceFunction.name == "begin": etInt else: etBool)
      of "step", "ready", "pollIo", "hasJob":
        valid = parameterTypes[0] == etInt and functionResult.kind == frSingle and functionResult.typ == etBool
      of "wakeAt", "takeJob", "faultStatus", "faultCode":
        valid = parameterTypes[0] == etInt and functionResult.kind == frSingle and functionResult.typ == etInt
      of "outcome":
        valid = parameterTypes[0] == etInt and functionResult.kind == frSingle and
          functionResult.typ.kind == etkClass and not functionResult.typ.isOptional and
          functionResult.typ.className.startsWith("eido.stdlib.concurrency.TaskResult<")
      of "release", "rejectJob":
        valid = parameterTypes[0] == etInt and functionResult.kind == frNone
      else: valid = false
    if not valid: failAt(sourceFunction.span, "invalid internal typed task runner")
    return
  if typedTaskValue:
    if sourceFunction.name == "unreachable":
      if parameterTypes.len != 0 or functionResult.kind != frSingle:
        failAt(sourceFunction.span, "invalid internal unreachable-value bridge")
      return
    if parameterTypes.len != 1 or functionResult.kind != frSingle or
        functionResult.typ != parameterTypes[0]:
      failAt(sourceFunction.span, "invalid internal typed payload bridge")
    return
  for index, parameterType in parameterTypes:
    if parameterType.isOptional:
      failAt(
        sourceFunction.parameters[index].typeRef.span,
        "native function parameters cannot use optional type '" &
          parameterType.displayName & "' in v0"
      )

    case parameterType.kind
    of etkFunction: failAt(sourceFunction.span, "native function parameters cannot use function references")
    of etkClass:
      failAt(
        sourceFunction.parameters[index].typeRef.span,
        "native function parameters cannot use class type '" &
          parameterType.className & "'"
      )
    of etkInterface:
      if typedRuntimeIdentity and index == 0 and
          parameterType.interfaceName == "eido.stdlib.concurrency.ExecutionRuntime":
        continue
      if typedWorkerEntry and index == 1 and
          parameterType.interfaceName == "eido.stdlib.concurrency.WorkerEntry":
        continue
      failAt(
        sourceFunction.parameters[index].typeRef.span,
        "native function parameters cannot use interface type '" &
          parameterType.interfaceName & "' in v0"
      )
    else:
      discard

  if functionResult.kind == frSingle:
    if functionResult.typ.isOptional:
      failAt(
        sourceFunction.result.typeRef.span,
        "native function results cannot use optional type '" &
          functionResult.typ.displayName & "' in v0"
      )

    case functionResult.typ.kind
    of etkFunction: failAt(sourceFunction.span, "native function results cannot use function references")
    of etkClass:
      failAt(
        sourceFunction.result.typeRef.span,
        "native function results cannot use class type '" &
          functionResult.typ.className & "'"
      )
    of etkInterface:
      failAt(
        sourceFunction.result.typeRef.span,
        "native function results cannot use interface type '" &
          functionResult.typ.interfaceName & "' in v0"
      )
    else:
      discard

## Converts one resolved interface contract to backend-neutral HIR.
proc lowerInterface(
  source: astDeclarations.InterfaceDecl,
  symbols: NominalSymbols,
  validator: TypedCaptureValidator,
  privateHelpers: PrivateHelperState
): HirInterface =
  var methods: seq[HirInterfaceMethod]
  for contract in symbols.requiredInterfaceMethods(source.name):
    methods.add analyzeInterfaceMethodContract(contract, symbols, validator, privateHelpers)

  HirInterface(
    span: source.span,
    sourceName: source.name,
    typ: symbols.getInterface(source.name).typ,
    extends: source.extends,
    methods: methods
  )

## Collects declarations in dependency-safe passes, then analyzes callable bodies.
proc analyzeProgramPass(
  program: astProgram.Program,
  target: ProjectTarget = ptExecutable,
  captureValidator: TypedCaptureValidator = nil,
  extraTypes: seq[TypeRef] = @[]
): hirProgram.HirProgram =
  let layoutSelections = analyzeLayoutSelections(program)
  let specializedProgram = specializeGenericClasses(program, extraTypes)
  let privateHelpers = initPrivateHelpers(specializedProgram.functions.len)
  validateStaticStorageReservations(specializedProgram)
  var symbols = initNominalSymbols()

  # Pass 1: establish interface identities before any signatures.
  for sourceInterface in specializedProgram.interfaces:
    if symbols.containsNominal(sourceInterface.name):
      failAt(
        sourceInterface.span,
        "duplicate nominal type '" & sourceInterface.name & "'"
      )

    symbols.addInterface InterfaceSymbol(
      name: sourceInterface.name,
      moduleName: sourceInterface.moduleName,
      typ: interfaceType(sourceInterface.name),
      extends: sourceInterface.extends,
      methods: @[],
      span: sourceInterface.span
    )

  # Pass 2: establish class identities.
  for sourceClass in specializedProgram.classes:
    if symbols.containsNominal(sourceClass.name):
      failAt(
        sourceClass.span,
        "duplicate nominal type '" & sourceClass.name & "'"
      )

    var implementedInterfaces: seq[string]
    for implemented in sourceClass.implements:
      implementedInterfaces.add implemented.name

    symbols.addClass ClassSymbol(
      behaviors: sourceClass.behaviors,
      name: sourceClass.name,
      moduleName: sourceClass.moduleName,
      typ: classType(sourceClass.name),
      representation: representationOf(sourceClass),
      implements: implementedInterfaces,
      hasInvariant: sourceClass.invariants.len > 0,
      fields: @[],
      classFields: @[],
      methods: @[],
      span: sourceClass.span
    )

  resolveCompositeRepresentations(specializedProgram.classes, symbols)

  # Pass 3: resolve interface inheritance and direct method contracts.
  validateInterfaceInheritance(specializedProgram.interfaces, symbols)
  resolveInterfaceMethods(specializedProgram.interfaces, symbols)
  validateInterfaceRedeclarations(specializedProgram.interfaces, symbols)

  # Pass 4: resolve class field schemas against the complete nominal registry.
  var analyzedClasses: seq[HirClass]
  for sourceClass in specializedProgram.classes:
    let analyzedClass = analyzeClass(sourceClass, symbols)
    analyzedClasses.add analyzedClass

    var classSymbol = symbols.getClass(sourceClass.name)
    for field in analyzedClass.fields:
      classSymbol.fields.add ClassFieldSymbol(
        behaviorName: field.behaviorName,
        name: field.sourceName,
        typ: field.typ,
        span: field.span
      )
    for field in analyzedClass.classFields:
      classSymbol.classFields.add ClassFieldSymbol(
        behaviorName: field.behaviorName,
        name: field.sourceName,
        typ: field.typ,
        span: field.span
      )
    symbols.addClass classSymbol

  # Pass 5: collect every class method signature before conformance/body analysis.
  var nextMethodId = 0
  for sourceClass in specializedProgram.classes:
    var classSymbol = symbols.getClass(sourceClass.name)

    for sourceMethod in sourceClass.methods:
      if classSymbol.containsMethod(sourceMethod.name):
        failAt(
          sourceMethod.span,
          "duplicate method '" & sourceMethod.name &
            "' in class '" & sourceClass.name & "'"
        )

      var parameterTypes: seq[EidoType]
      for parameter in sourceMethod.parameters:
        parameterTypes.add resolveDeclaredType(parameter.typeRef, symbols)

      let methodResult = resolveFunctionResult(sourceMethod.result, symbols)
      if sourceMethod.isNative and
          not isConcreteStorageTypeName(sourceClass.name) and
          not (sourceClass.span.embeddedSdk and (numericSdkFamily(sourceClass.name).len > 0 or isValueSemanticsSdk(sourceClass.name))):
        validateNativeSignature(
          sourceMethod,
          parameterTypes,
          methodResult,
          sourceClass.name == "eido.stdlib.concurrency.NativeWorkers" and
            sourceMethod.name == "start" and sourceMethod.span.embeddedSdk,
          sourceClass.name == "eido.stdlib.concurrency.NativeRuntimeIdentity" and
            sourceMethod.name == "identity" and sourceMethod.span.embeddedSdk,
          ((sourceClass.name.startsWith("eido.stdlib.concurrency.TaskValues<") and
            sourceMethod.name in ["present", "optional", "unreachable"]) or
            (sourceClass.name.startsWith("eido.stdlib.resources.ResourceValues<") and
            sourceMethod.name == "present")) and sourceMethod.span.embeddedSdk,
          sourceClass.name.startsWith("eido.stdlib.concurrency.NativeTaskRunner<") and
            sourceMethod.name in ["begin", "runDirect", "faultStatus", "faultCode", "canSuspend", "step", "wakeAt", "ready", "pollIo", "takeJob", "hasJob", "rejectJob", "outcome", "release"] and
            sourceMethod.span.embeddedSdk
        )

      let storageResultProvenance =
        if isConcreteStorageTypeName(sourceClass.name):
          case sourceMethod.name
          of "allocate", "allocateRaw", "allocateBits", "allocatePacked", "reserveAt",
              StorageInternalFromRaw, StorageInternalRaw:
            svpOwned
          of "borrowAddress", "view", "viewAt", "viewBits", "slice":
            svpBorrowed
          else:
            svpNotStorage
        else:
          inferStorageResultProvenance(sourceMethod)

      classSymbol.methods.add MethodSymbol(
        behaviorName: sourceMethod.behaviorName,
        id: MethodId(nextMethodId),
        name: sourceMethod.name,
        isNative: sourceMethod.isNative,
        kind:
          if sourceMethod.isNative: mkStatic
          else: inferMethodKind(sourceMethod),
        parameterTypes: parameterTypes,
        result: methodResult,
        storageResultProvenance: storageResultProvenance,
        span: sourceMethod.span
      )
      inc nextMethodId

    validateRepresentationMethods(classSymbol)
    symbols.addClass classSymbol

  # Private adapters are ordinary checked class implementations, but never
  # enter source name lookup. Reserve their method ID range now.
  privateHelpers.configurePrivateAdapters(nextMethodId,
    proc(source: astDeclarations.ClassDecl, owner: ClassSymbol,
        functions: FunctionSymbols, classes: NominalSymbols): HirClass =
      validateClassInterfaces(source, classes)
      result = analyzeClass(source, classes)
      result.compilerPrivate = true
      for meth in source.methods:
        result.methods.add analyzeMethod(meth, owner, owner.getMethod(meth.name),
          functions, classes, inheritedInterfaceContracts(source, meth.name, classes)))

  # Interface contract expressions may observe class-valued parameters, so lower
  # them only after every class method signature is available.
  var analyzedInterfaces: seq[HirInterface]
  for sourceInterface in specializedProgram.interfaces:
    analyzedInterfaces.add lowerInterface(sourceInterface, symbols, captureValidator, privateHelpers)

  # Pass 6: verify explicit class/interface architectural conformance.
  for sourceClass in specializedProgram.classes:
    validateClassInterfaces(sourceClass, symbols)

  # Pass 7: collect top-level function signatures.
  var functions = initFunctionSymbols(captureValidator)
  functions.privateHelpers = privateHelpers
  var mainFound = false
  var mainId = FunctionId(-1)

  for index, fn in specializedProgram.functions:
    if functions.contains(fn.name):
      failAt(fn.span, "duplicate function '" & fn.name & "'")

    var parameterTypes: seq[EidoType]
    for parameter in fn.parameters:
      parameterTypes.add resolveDeclaredType(parameter.typeRef, symbols)

    let functionResult = resolveFunctionResult(fn.result, symbols)
    if fn.isNative:
      validateNativeSignature(fn, parameterTypes, functionResult)

    let symbol = FunctionSymbol(
      id: FunctionId(index),
      name: fn.name,
      isNative: fn.isNative,
      parameterTypes: parameterTypes,
      result: functionResult,
      storageResultProvenance: inferStorageResultProvenance(fn),
      span: fn.span
    )
    functions.add symbol

    let localFunctionName =
      block:
        let separator = fn.name.rfind('.')
        if separator < 0: fn.name else: fn.name[separator + 1 .. ^1]

    if target == ptExecutable and localFunctionName == "main":
      if mainFound:
        failAt(fn.span, "executable project must declare exactly one function main()")
      if fn.isNative:
        failAt(fn.span, "main function cannot be native")
      mainFound = true
      mainId = symbol.id
      if fn.parameters.len != 0:
        failAt(fn.span, "main function must not declare parameters")

  if target == ptExecutable and not mainFound:
    fail(
      MissingMainDiagnosticCode,
      "executable project must declare function main()"
    )

  # Class-owned field initializers resolve after all callable signatures exist.
  for classIndex, sourceClass in specializedProgram.classes:
    functions.expansionOwner = sourceClass.name
    analyzeClassFieldInitializers(
      sourceClass, analyzedClasses[classIndex], functions, symbols
    )

  # Class invariants resolve after both method and top-level callable signatures exist.
  for classIndex, sourceClass in specializedProgram.classes:
    functions.expansionOwner = sourceClass.name
    let owner = symbols.getClass(sourceClass.name)
    analyzeClassInvariants(
      sourceClass, analyzedClasses[classIndex], owner, functions, symbols
    )

  # Pass 8: analyze class-owned method bodies.
  for classIndex, sourceClass in specializedProgram.classes:
    functions.expansionOwner = sourceClass.name
    let owner = symbols.getClass(sourceClass.name)
    for sourceMethod in sourceClass.methods:
      analyzedClasses[classIndex].methods.add analyzeMethod(
        sourceMethod,
        owner,
        owner.getMethod(sourceMethod.name),
        functions,
        symbols,
        inheritedInterfaceContracts(
          sourceClass,
          sourceMethod.name,
          symbols
        )
      )

  # Pass 9: analyze top-level function bodies.
  functions.expansionOwner = ""
  var analyzedFunctions: seq[HirFunction]
  for fn in specializedProgram.functions:
    analyzedFunctions.add analyzeFunction(
      fn,
      functions.get(fn.name),
      functions,
      symbols
    )

  let analyzedProgram = hirProgram.HirProgram(
    interfaces: analyzedInterfaces,
    classes: analyzedClasses & privateHelpers.privateClasses(),
    layouts: analyzeLayouts(specializedProgram.layouts, analyzedClasses),
    layoutSelections: layoutSelections,
    functions: analyzedFunctions & privateHelpers.privateDeclarations() & privateHelpers.completeDispatchers(),
    hasMain: mainFound,
    mainFunctionId: mainId
  )

  analyzedProgram

## Type check the original program, instantiate only the needed task result
## specializations, then lower explicit concurrency before effect validation.
proc analyzeProgram*(program: astProgram.Program, target: ProjectTarget = ptExecutable,
    captureValidator: TypedCaptureValidator = nil): hirProgram.HirProgram =
  result = analyzeProgramPass(program, target, captureValidator)
  let discovered = flowSeeds(result)
  if discovered.hasFlow:
    if discovered.types.len > 0:
      result = analyzeProgramPass(program, target, captureValidator, discovered.types)
    result.lowerFlows()
  let contractSafety = inferContractSafety(result)
  validateContractSafety(result, contractSafety)
