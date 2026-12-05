import std/[os, osproc, strutils, unittest, tempfiles, sequtils]
import project/model
import project/modules/loader
import pipeline/options
import tooling/compiler_service
import semantic/effects/suspension/inference
import backend/nim/toolchain/compiler as nimCompiler

const fixture = "tests/integration/function_references/module.yaml"

## Replace the entry source for a negative test without modifying the fixture.
proc withMain(code: string): EidoProject =
  result = loadModuleProject(fixture, ptExecutable)
  for source in result.sources.mitems:
    if source.path.endsWith("Main.eido"): source.text = code

suite "First-class function references":
  test "local copy, rebinding, parameters, return values, generic fields and CPS":
    let project = loadModuleProject(fixture, ptExecutable)
    let checked = checkProject(project)
    for diagnostic in checked.diagnostics: checkpoint(diagnostic.message)
    require checked.success
    let dispatchers = checked.program.functions.filterIt(it.sourceName.startsWith("@function_dispatch_"))
    check dispatchers.len >= 5
    var seeds: seq[CallableKey]
    var entries: seq[CallableKey]
    for cls in checked.program.classes:
      for meth in cls.methods:
        if cls.sourceName == "eido.stdlib.concurrency.Execution" and meth.sourceName == "sleep":
          seeds.add methodKey(meth.methodId)
        if cls.sourceName.endsWith(".ReferenceTask") and meth.sourceName == "run":
          entries.add methodKey(meth.methodId)
    require seeds.len == 1
    require entries.len == 1
    let suspension = inferSuspension(checked.program, seeds)
    check dispatchers.anyIt(suspension.maySuspend(it.functionId))
    check suspension.maySuspend(entries[0])
    let directory = createTempDir("eido-function-ref-", "")
    defer: removeDir(directory)
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy))
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "109"

  test "wrong arity is rejected":
    let result = checkProject(withMain("function main() returns Int { var op = add; return op(1); }"))
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "expects 2 arguments" in result.diagnostics[0].message

  test "function references require exact structural signature":
    let result = checkProject(withMain("function main() returns Int { return apply(zero, 1, 2); }"))
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "type mismatch" in result.diagnostics[0].message

  test "an optional reference requires an exists proof":
    let result = checkProject(withMain("function main() returns Int { var op = optionalCallback(false); return op(1, 2); }"))
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "definitely-present function reference" in result.diagnostics[0].message

  test "native function references are rejected at the language ABI boundary":
    var project = withMain("function main() returns Int { var op = nativeValue; return op(); }")
    for source in project.sources.mitems:
      if source.path.endsWith("operations.eido"):
        source.text.add "native function nativeValue() returns Int;"
    let result = checkProject(project)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "native function references are not supported" in result.diagnostics[0].message

  test "raw Storage cannot fabricate callable identities":
    let result = checkProject(withMain("function main() returns Int { var data = Storage<function(Int) returns Int>.memory.allocate(1); return 0; }"))
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "function references cannot be stored in raw Storage" in result.diagnostics[0].message

  test "contract checking conservatively sees every address-taken target":
    var project = withMain("function main() returns Int { var op = slow; var other = fast; return checkedCall(other, 1); }")
    for source in project.sources.mitems:
      if source.path.endsWith("operations.eido"):
        source.text.add "function checkedCall(function(Int) returns Int op, Int value) returns Int { require { op(value) >= 0; } return value; }"
    let result = checkProject(project)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "effectful function" in result.diagnostics[0].message

  test "local function values are not implicitly converted to integers":
    let result = checkProject(withMain("function main() returns Int { var op = add; return op; }"))
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "type mismatch" in result.diagnostics[0].message

  test "unused higher-order signatures do not require an address-taken target":
    let result = checkProject(withMain("function main() returns Int { return 0; }"))
    for diagnostic in result.diagnostics: checkpoint(diagnostic.message)
    check result.success
