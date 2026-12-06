## Embeds the manifest-defined Eido standard-library module tree into the compiler.
## Normal module projects receive its umbrella root through an implicit
## `eido.stdlib` dependency while declarations retain their owning child module.

import std/[os, strutils]
import ../source/source_unit
import ../project/model as projectModel
import ../project/modules/[manifest_parser, model]
import embedded_catalog

const
  BuiltinStdlibModuleName* = "eido.stdlib"
  BuiltinProcessModuleName* = "eido.stdlib.process"
  BuiltinIoModuleName* = "eido.stdlib.io"
  BuiltinStorageModuleName* = "eido.stdlib.storage"
  BuiltinCollectionsModuleName* = "eido.stdlib.collections"
  BuiltinMemoryModuleName* = "eido.stdlib.memory"
  BuiltinTextModuleName* = "eido.stdlib.text"
  BuiltinRuntimeModuleName* = "eido.stdlib.runtime"
  BuiltinManagedGcModuleName* = "eido.stdlib.memory.managed"

  BuiltinStdlibManifestPath* = "<eido-sdk>/stdlib/module.yaml"
  BuiltinProcessManifestPath* = "<eido-sdk>/stdlib/process/module.yaml"
  BuiltinIoManifestPath* = "<eido-sdk>/stdlib/io/module.yaml"
  BuiltinStorageManifestPath* = "<eido-sdk>/stdlib/storage/module.yaml"
  BuiltinCollectionsManifestPath* = "<eido-sdk>/stdlib/collections/module.yaml"
  BuiltinMemoryManifestPath* = "<eido-sdk>/stdlib/memory/module.yaml"
  BuiltinTextManifestPath* = "<eido-sdk>/stdlib/text/module.yaml"
  BuiltinRuntimeManifestPath* = "<eido-sdk>/stdlib/runtime/module.yaml"
  BuiltinManagedGcManifestPath* =
    "<eido-sdk>/stdlib/memory/managed/module.yaml"

  BuiltinStdlibManifestSource* = staticRead(
    "../../../stdlib/module.yaml"
  )
  BuiltinProcessManifestSource* = staticRead(
    "../../../stdlib/process/module.yaml"
  )
  BuiltinIoManifestSource* = staticRead(
    "../../../stdlib/io/module.yaml"
  )
  BuiltinStorageManifestSource* = staticRead(
    "../../../stdlib/storage/module.yaml"
  )
  BuiltinCollectionsManifestSource* = staticRead(
    "../../../stdlib/collections/module.yaml"
  )
  BuiltinMemoryManifestSource* = staticRead(
    "../../../stdlib/memory/module.yaml"
  )
  BuiltinTextManifestSource* = staticRead(
    "../../../stdlib/text/module.yaml"
  )
  BuiltinRuntimeManifestSource* = staticRead(
    "../../../stdlib/runtime/module.yaml"
  )
  BuiltinManagedGcManifestSource* = staticRead(
    "../../../stdlib/memory/managed/module.yaml"
  )

  BuiltinProcessSourcePath* = "eido://stdlib/process/process.eido"
  BuiltinConsoleSourcePath* = "eido://stdlib/io/console.eido"
  BuiltinRawStorageAlgorithmsSourcePath* = "eido://stdlib/storage/raw_algorithms.eido"
  BuiltinStorageSourcePath* = "eido://stdlib/storage/storage.eido"
  BuiltinAlignmentSourcePath* = "eido://stdlib/storage/alignment.eido"
  BuiltinAlignedHeapBackingSourcePath* = "eido://stdlib/storage/aligned_heap_backing.eido"
  BuiltinArraySourcePath* = "eido://stdlib/collections/array.eido"
  BuiltinStorageArraySourcePath* = "eido://stdlib/collections/storage_array.eido"
  BuiltinArraysSourcePath* = "eido://stdlib/collections/arrays.eido"
  BuiltinStringRuntimeSourcePath* = "eido://stdlib/text/string_runtime.eido"
  BuiltinCopyRuntimeSourcePath* = "eido://stdlib/runtime/copy_runtime.eido"
  BuiltinManagedIdentityIndexSourcePath* =
    "eido://stdlib/memory/managed/identity_index.eido"
  BuiltinMemoryValueRegistrySourcePath* =
    "eido://stdlib/memory/managed/memory_value_registry.eido"
  BuiltinMemoryTypeRegistrySourcePath* =
    "eido://stdlib/memory/managed/memory_type_registry.eido"
  BuiltinManagedHeapAllocatorSourcePath* =
    "eido://stdlib/memory/managed/managed_heap_allocator.eido"
  BuiltinManagedGcRuntimeSourcePath* =
    "eido://stdlib/memory/managed/managed_gc_runtime.eido"
  BuiltinMemoryRuntimeSourcePath* =
    "eido://stdlib/memory/managed/memory_runtime.eido"
  BuiltinManagedPolicySourcePath* =
    "eido://stdlib/memory/managed/policy.eido"

  BuiltinProcessSource* = staticRead(
    "../../../stdlib/process/process.eido"
  )
  BuiltinConsoleSource* = staticRead(
    "../../../stdlib/io/console.eido"
  )
  BuiltinRawStorageAlgorithmsSource* = staticRead(
    "../../../stdlib/storage/raw_algorithms.eido"
  )
  BuiltinStorageSource* = staticRead(
    "../../../stdlib/storage/storage.eido"
  )
  BuiltinAlignmentSource* = staticRead(
    "../../../stdlib/storage/alignment.eido"
  )
  BuiltinAlignedHeapBackingSource* = staticRead(
    "../../../stdlib/storage/aligned_heap_backing.eido"
  )
  BuiltinArraySource* = staticRead(
    "../../../stdlib/collections/array.eido"
  )
  BuiltinStorageArraySource* = staticRead(
    "../../../stdlib/collections/storage_array.eido"
  )
  BuiltinArraysSource* = staticRead(
    "../../../stdlib/collections/arrays.eido"
  )
  BuiltinStringRuntimeSource* = staticRead(
    "../../../stdlib/text/string_runtime.eido"
  )
  BuiltinCopyRuntimeSource* = staticRead(
    "../../../stdlib/runtime/copy_runtime.eido"
  )
  BuiltinManagedIdentityIndexSource* = staticRead(
    "../../../stdlib/memory/managed/identity_index.eido"
  )
  BuiltinMemoryValueRegistrySource* = staticRead(
    "../../../stdlib/memory/managed/memory_value_registry.eido"
  )
  BuiltinMemoryTypeRegistrySource* = staticRead(
    "../../../stdlib/memory/managed/memory_type_registry.eido"
  )
  BuiltinManagedHeapAllocatorSource* = staticRead(
    "../../../stdlib/memory/managed/managed_heap_allocator.eido"
  )
  BuiltinManagedGcRuntimeSource* = staticRead(
    "../../../stdlib/memory/managed/managed_gc_runtime.eido"
  )
  BuiltinMemoryRuntimeSource* = staticRead(
    "../../../stdlib/memory/managed/memory_runtime.eido"
  )
  BuiltinManagedPolicySource* = staticRead(
    "../../../stdlib/memory/managed/policy.eido"
  )

  BuiltinNativeSupportSource* = staticRead(
    "../../../stdlib/native/nim/eido_native.nim"
  )
  BuiltinSocketSupportSource* = staticRead(
    "../../../stdlib/native/nim/eido_native_sockets.nim"
  )
  BuiltinConcurrencySupportSource* = staticRead(
    "../../../stdlib/native/nim/eido_native_concurrency.nim"
  )
  BuiltinFileSupportSource* = staticRead(
    "../../../stdlib/native/nim/eido_native_files.nim"
  )
  BuiltinStorageSupportSource* = staticRead(
    "../../../stdlib/native/nim/eido_storage.nim"
  )

## Recursively materializes one embedded stdlib module from its manifest.
proc loadEmbeddedStdlibModule(
  manifestPath,
  parentCanonical,
  expectedLocalName: string,
  sources: var seq[SourceUnit],
  modules: var seq[ModuleSpec],
  embeddedSourcePaths: var seq[string]
): string =
  let payload = embeddedModule(manifestPath)
  let manifest = parseModuleManifest(payload.text, manifestPath)

  if expectedLocalName.len > 0 and manifest.name != expectedLocalName:
    raise newException(
      ValueError,
      "embedded stdlib child manifest '" & manifestPath &
        "' declares module '" & manifest.name &
        "' but parent declared child '" & expectedLocalName & "'"
    )

  let canonical =
    if parentCanonical.len == 0:
      "eido." & manifest.name
    else:
      parentCanonical & "." & manifest.name

  var spec = ModuleSpec(
    name: manifest.name,
    canonicalName: canonical,
    parentName: parentCanonical,
    manifestPath: manifestPath,
    directory: parentDir(manifestPath),
    dependencies: manifest.dependencies,
    exports: manifest.exports,
    allowsExternalImplementation: manifest.allowsExternalImplementation,
    adopts: manifest.adopts,
    syntaxImports: manifest.syntaxImports
  )

  let ownIndex = modules.len
  modules.add spec

  for embedded in payload.sources:
    if not embedded.policy and not embedded.syntax: continue
    if embedded.path in embeddedSourcePaths:
      raise newException(
        ValueError,
        "embedded stdlib source is declared more than once: " & embedded.path
      )
    embeddedSourcePaths.add embedded.path
    let payloadSource = ModulePolicySource(entry: embedded.entry, path: embedded.path, text: embedded.text)
    if embedded.syntax: modules[ownIndex].syntaxSources.add payloadSource
    else: modules[ownIndex].policySources.add payloadSource

  for embedded in payload.sources:
    if embedded.policy or embedded.syntax: continue
    if embedded.path in embeddedSourcePaths:
      raise newException(
        ValueError,
        "embedded stdlib source is declared more than once: " & embedded.path
      )
    embeddedSourcePaths.add embedded.path
    modules[ownIndex].sourcePaths.add embedded.path
    let origin =
      if manifest.policySources.len > 0:
        soMemoryPolicyRuntime
      elif manifestPath == BuiltinTextManifestPath or
          manifestPath == BuiltinRuntimeManifestPath:
        soLanguageRuntime
      else:
        soOrdinary
    let runtimeCapability =
      if manifestPath == BuiltinTextManifestPath:
        lrcString
      elif manifestPath == BuiltinRuntimeManifestPath:
        lrcClassCopy
      else:
        lrcNone
    sources.add initSourceUnit(
      sources.len,
      embedded.path,
      embedded.text,
      canonical,
      origin,
      runtimeCapability,
      embeddedSdk = true
    )

  for child in manifest.children:
    let childManifestPath =
      (parentDir(manifestPath) / child.path / "module.yaml").replace('\\', '/')
    let childCanonical = loadEmbeddedStdlibModule(
      childManifestPath,
      canonical,
      child.name,
      sources,
      modules,
      embeddedSourcePaths
    )
    modules[ownIndex].children.add childCanonical

  for provision in manifest.provides:
    modules[ownIndex].provides.add ModuleProvision(
      contract: provision.contract,
      providerModule: provision.by
    )

  canonical

## Materializes the embedded SDK stdlib as a standalone library project.
## Documentation/tooling can inspect the SDK without injecting a second copy.
proc builtinStdlibProject*(
  target: projectModel.ProjectTarget = projectModel.ptLibrary
): projectModel.EidoProject =
  var sources: seq[SourceUnit]
  var modules: seq[ModuleSpec]
  var embeddedSourcePaths: seq[string]

  let rootModule = loadEmbeddedStdlibModule(
    BuiltinStdlibManifestPath,
    "",
    "stdlib",
    sources,
    modules,
    embeddedSourcePaths
  )
  if rootModule != BuiltinStdlibModuleName:
    raise newException(
      ValueError,
      "embedded stdlib root must resolve to '" & BuiltinStdlibModuleName & "'"
    )

  projectModel.initModuleProject(
    target,
    sources,
    modules,
    rootModule
  )

## Adds the recursively manifest-defined SDK stdlib and makes its umbrella root
## an implicit dependency of the user project's root module.
proc addBuiltinStdlib*(
  sources: var seq[SourceUnit],
  modules: var seq[ModuleSpec],
  rootModule: string
) =
  for moduleSpec in modules:
    if moduleSpec.canonicalName == BuiltinStdlibModuleName or
        moduleSpec.canonicalName.startsWith(BuiltinStdlibModuleName & "."):
      raise newException(
        ValueError,
        "module identity '" & moduleSpec.canonicalName &
          "' is reserved by the Eido SDK"
      )

  var embeddedSourcePaths: seq[string]
  let stdlibRoot = loadEmbeddedStdlibModule(
    BuiltinStdlibManifestPath,
    "",
    "stdlib",
    sources,
    modules,
    embeddedSourcePaths
  )
  if stdlibRoot != BuiltinStdlibModuleName:
    raise newException(
      ValueError,
      "embedded stdlib root must resolve to '" & BuiltinStdlibModuleName & "'"
    )

  for index in 0 ..< modules.len:
    if modules[index].canonicalName == rootModule:
      if BuiltinStdlibModuleName notin modules[index].dependencies:
        modules[index].dependencies.add BuiltinStdlibModuleName
      return

  raise newException(
    ValueError,
    "compiler invariant: root module '" & rootModule & "' was not loaded"
  )
