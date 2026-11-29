import std/[os, osproc, strutils, unittest, tempfiles]
import project/model
import project/modules/loader
import pipeline/options
import tooling/compiler_service
import backend/nim/toolchain/compiler as nimCompiler

const
  fixture = "tests/integration/declaration_syntax/module.yaml"
  trust = @["declaration_example.declare"]

## Replace one fixture source without modifying the checked-in fixture.
proc replaceSource(project: var EidoProject, filename, content: string) =
  for source in project.sources.mitems:
    if source.path.endsWith("/" & filename): source.text = content

suite "Declaration syntax expansion":
  test "generated functions and classes use normal module/type/contract semantics under GC":
    let project = loadModuleProject(fixture, ptExecutable)
    check not checkProject(project).success
    let checked = checkProject(project, trust)
    for diagnostic in checked.diagnostics: checkpoint(diagnostic.message)
    require checked.success
    let directory = createTempDir("eido-declaration-syntax-", "")
    defer: removeDir(directory)
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    check "MacroHost" notin source
    check "Syntax_functionDeclaration" notin source
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "24"

  test "generated declarations cannot violate ordinary return type checking":
    var project = loadModuleProject(fixture, ptExecutable)
    project.replaceSource("add.eido", "define add(Int a, Int b) returns Int { return true; }")
    let result = checkProject(project, trust)
    check not result.success
    check "type mismatch" in result.diagnostics[0].message

  test "generated classes must satisfy their declared interface":
    var project = loadModuleProject(fixture, ptExecutable)
    project.replaceSource("Counter.eido", "record Counter implements Reader [Int value] method get(Bool offset) returns Int { return self.value; }")
    let result = checkProject(project, trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "interface" in result.diagnostics[0].message

  test "file organization applies to the expanded declarations":
    var project = loadModuleProject(fixture, ptExecutable)
    project.replaceSource("Main.eido", "function main() returns Int { return 1; } define other() returns Int { return 2; }")
    let result = checkProject(project, trust)
    check not result.success
    check "main must contain no other" in result.diagnostics[0].message

  test "duplicate generated function names are rejected":
    var project = loadModuleProject(fixture, ptExecutable)
    project.replaceSource("add.eido", "define add(Int a, Int b) returns Int { return a + b; } define add(Int a, Int b) returns Int { return a; }")
    let result = checkProject(project, trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "duplicate" in result.diagnostics[0].message

  test "contracts on generated functions still execute":
    var project = loadModuleProject(fixture, ptExecutable)
    project.replaceSource("Main.eido", "function main() returns Int { return add(-1, 2); }")
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    let directory = createTempDir("eido-declaration-contract-", "")
    defer: removeDir(directory)
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode != 0

  test "generated declarations cannot bypass class return ownership":
    var project = loadModuleProject(fixture, ptExecutable)
    project.replaceSource("Main.eido", "function main() returns Int { return 0; }")
    project.replaceSource("wrap.eido", "define wrap(Box<Int> x) returns Box<Int> { return x; }")
    let result = checkProject(project, trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "fresh/detached" in result.diagnostics[0].message

  test "captured types must resolve through normal type checking":
    var project = loadModuleProject(fixture, ptExecutable)
    project.replaceSource("Main.eido", "function main() returns Int { return 0; }")
    project.replaceSource("wrap.eido", "define wrap(Int x) returns Missing { return x; }")
    let result = checkProject(project, trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "Missing" in result.diagnostics[0].message
