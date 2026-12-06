## Generic host for compiler-standard Eido compile-time phases.
## A phase is ordinary Eido source compiled to a cached build-machine executable.
## Its private native module receives a per-invocation semantic snapshot.

import std/[hashes, os, osproc, sets, strutils, sha1, times]
import ../backend/nim/emitter/program_emitter
import ../backend/nim/toolchain/compiler as nimCompiler
import ../backend/nim/toolchain/native_support
import ../frontend/parser/project_parser
import ../project/model as projectModel
import ../project/modules/[manifest_parser]
import ../project/modules/model as moduleModel
import ../semantic/analysis/program_analysis
import ../semantic/modules/architecture_validation
import ../source/source_unit
import ../stdlib/builtin_sources

type
  CompileTimePhaseSource* = object
    ## Manifest-relative source entry and compiler-owned source text.
    entry*: string
    text*: string

## Ensures one compiler cache directory exists before phase artifacts are written.
proc ensureDirectory(path: string) =
  if not dirExists(path):
    createDir(path)

## Returns the shared cache root for compiler-standard Eido phase artifacts.
proc compileTimeCacheRoot(): string =
  let root = getCacheDir("eido")
  ensureDirectory(root)
  result = root / "compile-time"
  ensureDirectory(result)

## Compiles one compiler-owned Eido phase module without recursively invoking
## standard compile-time phases.
proc lowerPhaseModuleToNim(
  phaseName,
  manifestSource: string,
  phaseSources: seq[CompileTimePhaseSource]
): string =
  let manifestPath =
    "<eido-compile-time>/" & phaseName & "/module.yaml"
  let manifest = parseModuleManifest(manifestSource, manifestPath)

  if manifest.children.len > 0 or
      manifest.dependencies.len > 0 or
      manifest.provides.len > 0 or
      manifest.exports.len > 0 or
      manifest.allowsExternalImplementation.len > 0 or
      manifest.syntaxSources.len > 0 or manifest.syntaxImports.len > 0:
    raise newException(
      ValueError,
      "compiler-standard Eido phase modules must remain private and self-contained"
    )

  if manifest.sources.len != phaseSources.len:
    raise newException(
      ValueError,
      "compiler-standard Eido phase source set does not match its module manifest"
    )

  let canonicalName = "eido.compile_time." & manifest.name
  let phaseDirectory = "<eido-compile-time>/" & phaseName
  var sourceUnits: seq[SourceUnit]
  var sourcePaths: seq[string]
  var seenEntries = initHashSet[string]()

  for sourceEntry in manifest.sources:
    var found = false
    for phaseSource in phaseSources:
      if phaseSource.entry != sourceEntry:
        continue
      if sourceEntry in seenEntries:
        raise newException(
          ValueError,
          "compiler-standard Eido phase source is declared more than once: " &
            sourceEntry
        )

      seenEntries.incl sourceEntry
      let sourcePath = phaseDirectory & "/" & sourceEntry
      sourcePaths.add sourcePath
      sourceUnits.add initSourceUnit(
        sourceUnits.len,
        sourcePath,
        phaseSource.text,
        canonicalName
      )
      found = true
      break

    if not found:
      raise newException(
        ValueError,
        "compiler-standard Eido phase manifest references missing source '" &
          sourceEntry & "'"
      )

  # Compile-time APIs use ordinary Eido String values for names and diagnostics.
  # Attach the same policy-independent String runtime used by target compilation.
  let stringRuntimePath = "<eido-compile-time>/runtime/string_runtime.eido"
  sourcePaths.add stringRuntimePath
  sourceUnits.add initSourceUnit(
    sourceUnits.len,
    stringRuntimePath,
    BuiltinStringRuntimeSource,
    canonicalName,
    soLanguageRuntime,
    lrcString, embeddedSdk = true
  )

  # The private compile-time String runtime is ordinary Eido code over
  # Storage. Give the phase the same SDK Storage source/visibility as targets,
  # rather than relying on a previously cached phase executable.
  sourceUnits.add initSourceUnit(
    sourceUnits.len, BuiltinStorageSourcePath,
    BuiltinStorageSource, BuiltinStorageModuleName, embeddedSdk = true
  )
  sourceUnits.add initSourceUnit(
    sourceUnits.len, BuiltinAlignmentSourcePath,
    BuiltinAlignmentSource, BuiltinStorageModuleName, embeddedSdk = true
  )
  sourceUnits.add initSourceUnit(
    sourceUnits.len, BuiltinRawStorageAlgorithmsSourcePath,
    BuiltinRawStorageAlgorithmsSource, BuiltinStorageModuleName, embeddedSdk = true
  )
  let storageModule = moduleModel.ModuleSpec(
    name: "storage",
    canonicalName: BuiltinStorageModuleName,
    parentName: "",
    manifestPath: BuiltinStorageManifestPath,
    directory: "<eido-sdk>/stdlib/storage",
    sourcePaths: @[BuiltinStorageSourcePath, BuiltinAlignmentSourcePath, BuiltinRawStorageAlgorithmsSourcePath],
    children: @[],
    dependencies: @[],
    exports: @["Storage", "Alignment"],
    provides: @[],
    adopts: @[]
  )

  let phaseModule = moduleModel.ModuleSpec(
    name: manifest.name,
    canonicalName: canonicalName,
    parentName: "",
    manifestPath: manifestPath,
    directory: phaseDirectory,
    sourcePaths: sourcePaths,
    children: @[],
    dependencies: @[BuiltinStorageModuleName],
    exports: @[],
    provides: @[],
    adopts: manifest.adopts
  )
  let project = projectModel.initModuleProject(
    projectModel.ptExecutable,
    sourceUnits,
    @[phaseModule, storageModule],
    canonicalName
  )

  var parsed = parseProject(project)
  resolveModuleArchitecture(parsed, project)
  let analyzed = analyzeProgram(parsed, project.target)
  validateResolvedDirectoryUses(parsed, analyzed, project)
  emitNim(analyzed)

## Derives a cache fingerprint from one phase module and its private native bridge.
proc phaseFingerprint(
  manifestSource: string,
  phaseSources: seq[CompileTimePhaseSource],
  nativeSupport: string
): string =
  var content = manifestSource
  for phaseSource in phaseSources:
    content.add "\n" & phaseSource.entry & "\n" & phaseSource.text
  $hash(content & "\n" & nativeSupport & "\n" &
    BuiltinStorageSource & BuiltinRawStorageAlgorithmsSource & BuiltinAlignmentSource & BuiltinStringRuntimeSource &
    BuiltinStorageSupportSource & "\n" & BuiltinNativeSupportSource &
    BuiltinSocketSupportSource & BuiltinConcurrencySupportSource & BuiltinFileSupportSource)

## Builds or reuses one cached build-machine executable for an Eido phase.
proc materializePhaseExecutable(
  phaseName,
  manifestSource,
  nativeSupport: string,
  phaseSources: seq[CompileTimePhaseSource],
  generatedNim: string = ""
): string =
  let root = compileTimeCacheRoot()
  let fingerprint = phaseFingerprint(
    manifestSource,
    phaseSources,
    nativeSupport
  )
  let phaseDirectory = root / (phaseName & "-" & fingerprint)
  ensureDirectory(phaseDirectory)

  let supportDirectory = phaseDirectory / "native"
  ensureDirectory(supportDirectory)

  let supportPath = supportDirectory / "eido_native.nim"
  if not fileExists(supportPath) or readFile(supportPath) != nativeSupport:
    let temporarySupport = supportPath & "." & $getCurrentProcessId()
    writeFile(temporarySupport, nativeSupport)
    moveFile(temporarySupport, supportPath)

  let executablePath = phaseDirectory / (phaseName & "-phase" & ExeExt)
  if fileExists(executablePath):
    return executablePath

  # Multiple compiler processes may populate one cache entry concurrently.
  # Each builds a process-local artifact and atomically renames the final binary.
  let suffix = $getCurrentProcessId()
  let temporaryExecutable = phaseDirectory / (phaseName & "-phase." & suffix & ExeExt)
  let generatedSource = phaseDirectory / (phaseName & "_phase_" & suffix & ".nim")

  nimCompiler.compileWithNim(
    (if generatedNim.len > 0: generatedNim else: lowerPhaseModuleToNim(phaseName, manifestSource, phaseSources)),
    temporaryExecutable,
    generatedSource,
    additionalImportPaths = @[supportDirectory]
  )

  try:
    moveFile(temporaryExecutable, executablePath)
  except OSError:
    if fileExists(executablePath):
      if fileExists(temporaryExecutable):
        removeFile(temporaryExecutable)
    else:
      raise

  if fileExists(generatedSource):
    removeFile(generatedSource)

  executablePath

## Runs one private compile-time Eido phase and returns its protocol output.
proc runCompileTimeEidoPhase*(
  phaseName,
  manifestSource,
  nativeSupport,
  snapshot: string,
  phaseSources: seq[CompileTimePhaseSource]
): seq[string] =
  let executablePath =
    materializePhaseExecutable(
      phaseName,
      manifestSource,
      nativeSupport,
      phaseSources
    )
  let invocationDirectory = compileTimeCacheRoot() / "invocations"
  ensureDirectory(invocationDirectory)

  let snapshotPath =
    invocationDirectory / (phaseName & "-" & $getCurrentProcessId() & ".json")
  writeFile(snapshotPath, snapshot)

  let process = startProcess(
    executablePath,
    args = @[snapshotPath],
    options = {poUsePath, poStdErrToStdOut}
  )
  let (lines, exitCode) = process.readLines()
  process.close()

  if fileExists(snapshotPath):
    removeFile(snapshotPath)

  if exitCode != 0:
    raise newException(
      OSError,
      "compiler-standard Eido phase '" & phaseName & "' failed:\n" &
        lines.join("\n")
    )

  lines


## Fingerprint the toolchain and actual native support used by workers.
## Generated Nim is the compiler-output identity, so identical worker code
## can be shared by CLI, editor, and test executables without stale code reuse.
proc workerToolchainIdentity(): string =
  let nim = findExe(getEnv("NIM", "nim"))
  if nim.len == 0: raise newException(OSError, "Nim compiler not found")
  var data = nim & $getFileSize(nim) & $getLastModificationTime(nim) & hostOS & hostCPU
  let cc = findExe(getEnv("CC", "gcc"))
  if cc.len > 0:
    data.add cc & $getFileSize(cc) & $getLastModificationTime(cc)
  data.add getCurrentDir()
  for name in ["PATH", "HOME", "CC", "CFLAGS", "CPPFLAGS", "LDFLAGS", "NIMFLAGS",
      "NIMBLE_DIR", "XDG_CONFIG_HOME", "LIBRARY_PATH", "CPATH", "C_INCLUDE_PATH",
      "GCC_EXEC_PREFIX", "COMPILER_PATH", "EIDO_NATIVE_NIM_PATH"]:
    data.add "\n" & name & "=" & getEnv(name)
  for path in [getConfigDir() / "nim" / "nim.cfg", getHomeDir() / ".nim.cfg",
      "/etc/nim/nim.cfg", getCurrentDir() / "nim.cfg", getCurrentDir() / "config.nims"]:
    if fileExists(path): data.add "\n" & path & "\n" & readFile(path)
  let support = nativeSupportPath()
  for name in ["eido_native.nim", "eido_storage.nim", "eido_native_sockets.nim", "eido_native_concurrency.nim", "eido_native_files.nim"]:
    let path = support / name
    if fileExists(path): data.add "\n" & name & "\n" & readFile(path)
  $secureHash(data)

## Materialize a caller-authorized private worker. Reuse only when its actual
## lowered program, bridge and known toolchain configuration are identical.
proc prepareCompileTimeWorker*(manifestSource, nativeSupport: string,
    phaseSources: seq[CompileTimePhaseSource]): string =
  let generated = lowerPhaseModuleToNim("syntax_worker", manifestSource, phaseSources)
  let identity = $secureHash(workerToolchainIdentity() & "\n" & generated & "\n" & nativeSupport)
  materializePhaseExecutable("syntax_" & identity, manifestSource, nativeSupport, phaseSources,
    generatedNim = generated)
