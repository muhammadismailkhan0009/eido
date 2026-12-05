import std/[os, osproc, strutils, unittest, tempfiles, sequtils]
import project/model
import project/modules/loader
import pipeline/options
import tooling/compiler_service
import backend/nim/toolchain/compiler as nimCompiler

const
  fixture = "tests/integration/sdk_syntax/module.yaml"
  trust = @["eido.stdlib.syntax.types", "eido.stdlib.syntax.lambda",
    "eido.stdlib.syntax.pipeline", "eido.stdlib.syntax.concurrency"]

suite "Embedded syntax providers":
  test "four SDK libraries compose with type grammar and CPS under GC":
    let project = loadModuleProject(fixture, ptExecutable)
    for provider in trust:
      let modules = project.modules.filterIt(it.canonicalName == provider)
      require modules.len == 1
      check modules[0].syntaxSources.len == 1
      check modules[0].sourcePaths.len == 0
    check project.sources.allIt(not it.path.contains("/syntax/"))
    let checked = checkProject(project, trust)
    for diagnostic in checked.diagnostics: checkpoint(diagnostic.message)
    require checked.success
    let directory = createTempDir("eido-sdk-syntax-", "")
    defer: removeDir(directory)
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    check "MacroHost" notin source
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let run = execCmdEx(quoteShell(output))
    checkpoint(run.output)
    check run.exitCode == 0
    check run.output.strip() == "48"

  test "embedded syntax still needs explicit trust":
    let checked = checkProject(loadModuleProject(fixture, ptExecutable))
    check not checked.success
    check "explicit trust" in checked.diagnostics[0].message

  test "unknown types inside extension syntax receive ordinary diagnostics":
    var project = loadModuleProject(fixture, ptExecutable)
    for source in project.sources.mitems:
      if source.path.endsWith("/Holder.eido"):
        source.text = "class Holder { behavior operations { Maybe[Missing] value; Callable[Int] => Int callback; } }"
    let checked = checkProject(project, trust)
    check not checked.success
    checkpoint(checked.diagnostics[0].message)
    check "Missing" in checked.diagnostics[0].message

  test "type expansion does not permit optional interface implementation":
    var project = loadModuleProject(fixture, ptExecutable)
    for source in project.sources.mitems:
      if source.path.endsWith("/Holder.eido"):
        source.text = "class Holder implements Maybe[TaskBody<Int>] {}"
    let checked = checkProject(project, trust)
    check not checked.success
    check "implemented interface type cannot be optional" in checked.diagnostics[0].message

  test "trust alone does not activate type syntax":
    var project = loadModuleProject(fixture, ptExecutable)
    for module in project.modules.mitems:
      if module.canonicalName == project.rootModule:
        module.syntaxImports = module.syntaxImports.filterIt(it != trust[0])
    let checked = checkProject(project, trust)
    check not checked.success
