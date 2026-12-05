import std/[os, osproc, strutils, unittest, tempfiles, sequtils]
import project/model
import project/modules/loader
import pipeline/options
import tooling/compiler_service
import backend/nim/toolchain/compiler as nimCompiler

const
  fixture = "tests/integration/syntax_extensions/module.yaml"
  trust = @["syntax_example.pipeline", "syntax_example.arithmetic", "syntax_example.forms"]

suite "Library-defined syntax":
  test "real Eido workers register independent grammar and expand native target":
    let project = loadModuleProject(fixture, ptExecutable)
    check project.sources.allIt(not it.path.endsWith("Extension.eido"))
    check not checkProject(project).success
    check not checkProject(project, @["syntax_example.pipeline"]).success
    check checkProject(project, trust).success
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    check "MacroHost" notin source
    check "Syntax_operand" notin source
    let directory = createTempDir("eido-syntax-test-", "")
    defer: removeDir(directory)
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "174"

  test "generated code receives ordinary semantic validation":
    var project = loadModuleProject(fixture, ptExecutable)
    for source in project.sources.mitems:
      if source.path.endsWith("Main.eido"):
        source.text = "function main() returns Int { return 5 |> missing; }"
    let result = checkProject(project, trust)
    check not result.success
    check result.diagnostics.len > 0

  test "module activation is explicit and not inherited by siblings":
    var project = loadModuleProject(fixture, ptExecutable)
    for module in project.modules.mitems:
      if module.canonicalName == "syntax_example":
        module.syntaxImports = @["syntax_example.pipeline"]
    let result = checkProject(project, trust)
    check not result.success

  test "independently registered conflicting operators are rejected":
    var project = loadModuleProject(fixture, ptExecutable)
    for module in project.modules.mitems:
      if module.canonicalName == "syntax_example.arithmetic":
        module.syntaxSources[0].text = """
function main() {
    while (MacroHost.operations.next()) {
        Grammar.operations.infix("conflicting", "|>", "additive", Grammar.operations.left());
        MacroHost.operations.finishRegistration();
    }
}
"""
    let result = checkProject(project, trust)
    check not result.success

  test "worker crash or invalid result is a diagnostic, not a target crash":
    var project = loadModuleProject(fixture, ptExecutable)
    for module in project.modules.mitems:
      if module.canonicalName == "syntax_example.pipeline":
        module.syntaxSources[0].text = """
function main() {
    while (MacroHost.operations.next()) {
        if (MacroHost.operations.registration()) {
            Grammar.operations.infix("pipe", "|>", "additive", Grammar.operations.left());
            MacroHost.operations.finishRegistration();
        } else {
            MacroHost.operations.finishExpansion(999999);
        }
    }
}
"""
    let result = checkProject(project, trust)
    check not result.success
    check result.diagnostics.len > 0

  test "request-scoped handles reject use from a previous expansion":
    var project = loadModuleProject(fixture, ptExecutable)
    for source in project.sources.mitems:
      if source.path.endsWith("Main.eido"):
        source.text = "function main() returns Int { return 1 |> 2 |> 3; }"
    for module in project.modules.mitems:
      if module.canonicalName == "syntax_example.pipeline":
        module.syntaxSources[0].text = """
function main() {
    var saved = 0;
    while (MacroHost.operations.next()) {
        if (MacroHost.operations.registration()) {
            Grammar.operations.infix("pipe", "|>", "additive", Grammar.operations.left());
            MacroHost.operations.finishRegistration();
        } else {
            if (saved == 0) {
                set saved = Syntax.operations.operand(0);
                MacroHost.operations.finishExpansion(saved);
            } else {
                MacroHost.operations.finishExpansion(saved);
            }
        }
    }
}
"""
    let result = checkProject(project, trust)
    check not result.success
    check result.diagnostics.len > 0
    check "syntax expansion syntax_example.pipeline.pipe" in result.diagnostics[0].message

  test "qualified grammar category references require the provider to be activated":
    var project = loadModuleProject(fixture, ptExecutable)
    for module in project.modules.mitems:
      if module.canonicalName == "syntax_example":
        module.syntaxImports = @["syntax_example.arithmetic"]
    let result = checkProject(project, trust)
    check not result.success
    check "unknown or recursive grammar category" in result.diagnostics[0].message

  test "library can reject an expansion with its own source-bound diagnostic":
    var project = loadModuleProject(fixture, ptExecutable)
    for source in project.sources.mitems:
      if source.path.endsWith("Main.eido"):
        source.text = "function main() returns Int { return 5 |> missing; }"
    for module in project.modules.mitems:
      if module.canonicalName == "syntax_example.pipeline":
        module.syntaxSources[0].text = """
function main() {
    while (MacroHost.operations.next()) {
        if (MacroHost.operations.registration()) {
            Grammar.operations.infix("pipe", "|>", "additive", Grammar.operations.left());
            MacroHost.operations.finishRegistration();
        } else {
            MacroHost.operations.reject("pipeline operand rejected by provider");
        }
    }
}
"""
    let result = checkProject(project, trust)
    require not result.success
    require result.diagnostics.len > 0
    check "syntax_example.pipeline.pipe" in result.diagnostics[0].message
    check "pipeline operand rejected by provider" in result.diagnostics[0].message
    check result.diagnostics[0].span.sourcePath.endsWith("Main.eido")
