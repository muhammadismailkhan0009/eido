## Parses the user-facing Eido command line.
## Project commands may discover module.yaml, while standalone compile remains manifest-free.

import std/[os, strutils]
import ../../../../compiler/src/pipeline/options
export options

type
  CliCommand* = enum
    ccHelp,
    ccVersion,
    ccBuild,
    ccCheck,
    ccDoc,
    ccRun,
    ccTest,
    ccClean,
    ccCompile

  CliOptions* = object
    command*: CliCommand
    modulePath*: string
    testTarget*: string
    outputPath*: string
    sourcePaths*: seq[string]
    applicationArgs*: seq[string]
    memoryPolicy*: MemoryPolicySelection
    documentStdlib*: bool
    concurrencySafety*: bool
    trustedSyntaxModules*: seq[string]

const
  MemoryOptionPrefix = "--memory="

## Returns the default Eido project-tool and standalone compiler usage.
proc usage*(): string =
  "Eido compiler and project tool\n\n" &
  "Usage:\n" &
  "  eido build [module.yaml] [--memory=gc|manual|none|<policy-module>] [--trust-syntax=<module>] [-o <output>]\n" &
  "  eido check [module.yaml] [--trust-syntax=<module>] [--concurrency-safety]\n" &
  "  eido doc [module.yaml] [-o <directory>]\n" &
  "  eido doc --stdlib [-o <directory>]\n" &
  "  eido run [module.yaml] [--memory=gc|manual|none|<policy-module>] [--trust-syntax=<module>] [-- <application args...>]\n" &
  "  eido test [project-directory|module.yaml] [--memory=gc|manual|none|<policy-module>]\n" &
  "  eido clean [module.yaml]\n" &
  "  eido compile <source.eido>... [--memory=gc|manual|none|<policy-module>] -o <output>\n" &
  "  eido --help\n" &
  "  eido --version"

## Rejects explicit project entrypoints that are not module.yaml.
proc requireModuleManifest(path: string) =
  if path.extractFilename != "module.yaml":
    raise newException(
      ValueError,
      "Eido projects use module.yaml as their architecture root\n" & usage()
    )

## Parses one --memory=<policy> option when present.
proc parseMemoryOption(arg: string, options: var CliOptions): bool =
  if not arg.startsWith(MemoryOptionPrefix):
    return false

  let name = arg[MemoryOptionPrefix.len .. ^1]
  if name.len == 0:
    raise newException(ValueError, usage())
  options.memoryPolicy =
    case name
    of "gc": DefaultMemoryPolicy
    of "manual", "none": NoMemoryPolicy
    else: selectMemoryPolicy(name)
  true

## Explicitly authorize one named native syntax provider for this invocation.
proc parseSyntaxTrust(arg: string, options: var CliOptions): bool =
  const prefix = "--trust-syntax="
  if not arg.startsWith(prefix): return false
  let name = arg[prefix.len .. ^1]
  if name.len == 0: raise newException(ValueError, usage())
  if name notin options.trustedSyntaxModules: options.trustedSyntaxModules.add name
  true

## Parses an optional explicit manifest at the current argument index.
proc parseOptionalManifest(
  args: seq[string],
  index: var int,
  options: var CliOptions
) =
  if index < args.len and not args[index].startsWith("-"):
    options.modulePath = args[index]
    requireModuleManifest(options.modulePath)
    inc index

## Parses the project build command with optional output and memory policy.
proc parseBuild(args: seq[string]): CliOptions =
  result.command = ccBuild
  result.memoryPolicy = DefaultMemoryPolicy
  var index = 1
  parseOptionalManifest(args, index, result)

  while index < args.len:
    if parseMemoryOption(args[index], result) or parseSyntaxTrust(args[index], result):
      inc index
      continue
    if args[index] == "-o" and index + 1 < args.len:
      if result.outputPath.len > 0:
        raise newException(ValueError, usage())
      result.outputPath = args[index + 1]
      index += 2
      continue
    raise newException(ValueError, usage())

## Parses one project command that accepts only an optional explicit manifest.
proc parseManifestOnly(args: seq[string], command: CliCommand): CliOptions =
  result.command = command
  result.memoryPolicy = DefaultMemoryPolicy
  var index = 1
  parseOptionalManifest(args, index, result)
  while command == ccCheck and index < args.len:
    if args[index] == "--concurrency-safety":
      result.concurrencySafety = true
    elif not parseSyntaxTrust(args[index], result): break
    inc index
  if index != args.len:
    raise newException(ValueError, usage())

## Parses project documentation generation with an optional output directory.
proc parseDoc(args: seq[string]): CliOptions =
  result.command = ccDoc
  result.memoryPolicy = DefaultMemoryPolicy
  var index = 1
  parseOptionalManifest(args, index, result)

  while index < args.len:
    if args[index] == "--stdlib":
      if result.modulePath.len > 0 or result.documentStdlib:
        raise newException(ValueError, usage())
      result.documentStdlib = true
      inc index
      continue
    if args[index] == "-o" and index + 1 < args.len:
      if result.outputPath.len > 0:
        raise newException(ValueError, usage())
      result.outputPath = args[index + 1]
      index += 2
      continue
    raise newException(ValueError, usage())

## Parses project execution with memory policy and application arguments.
proc parseRun(args: seq[string]): CliOptions =
  result.command = ccRun
  result.memoryPolicy = DefaultMemoryPolicy
  var index = 1
  parseOptionalManifest(args, index, result)

  while index < args.len and args[index] != "--":
    if parseMemoryOption(args[index], result) or parseSyntaxTrust(args[index], result):
      inc index
      continue
    raise newException(ValueError, usage())

  if index < args.len and args[index] == "--":
    inc index
    if index < args.len:
      result.applicationArgs = args[index .. ^1]

## Parses package/project test execution with optional memory policy.
proc parseTest(args: seq[string]): CliOptions =
  result.command = ccTest
  result.memoryPolicy = DefaultMemoryPolicy
  var index = 1

  if index < args.len and not args[index].startsWith("-"):
    result.testTarget = args[index]
    inc index

  while index < args.len:
    if parseMemoryOption(args[index], result):
      inc index
      continue
    raise newException(ValueError, usage())

## Parses standalone source compilation without the project/module loader.
proc parseCompile(args: seq[string]): CliOptions =
  result.command = ccCompile
  result.memoryPolicy = DefaultMemoryPolicy
  var index = 1

  while index < args.len:
    if parseMemoryOption(args[index], result):
      inc index
      continue

    if args[index] == "-o":
      if index + 1 >= args.len or result.outputPath.len > 0:
        raise newException(ValueError, usage())
      result.outputPath = args[index + 1]
      index += 2
      continue

    let sourcePath = args[index]
    if sourcePath.splitFile.ext != ".eido":
      raise newException(
        ValueError,
        "standalone compilation accepts only .eido source files\n" & usage()
      )
    result.sourcePaths.add sourcePath
    inc index

  if result.sourcePaths.len == 0 or result.outputPath.len == 0:
    raise newException(ValueError, usage())

## Parses all supported project-tool and standalone compiler commands.
proc parseArgs*(args: seq[string]): CliOptions =
  if args.len == 0:
    return CliOptions(command: ccHelp, memoryPolicy: DefaultMemoryPolicy)

  case args[0]
  of "help", "--help", "-h":
    if args.len != 1:
      raise newException(ValueError, usage())
    CliOptions(command: ccHelp, memoryPolicy: DefaultMemoryPolicy)
  of "version", "--version", "-V":
    if args.len != 1:
      raise newException(ValueError, usage())
    CliOptions(command: ccVersion, memoryPolicy: DefaultMemoryPolicy)
  of "build": parseBuild(args)
  of "check": parseManifestOnly(args, ccCheck)
  of "doc": parseDoc(args)
  of "run": parseRun(args)
  of "test": parseTest(args)
  of "clean": parseManifestOnly(args, ccClean)
  of "compile": parseCompile(args)
  else: raise newException(ValueError, usage())
