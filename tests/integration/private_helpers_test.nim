import std/[os, osproc, strutils, unittest, tempfiles, sequtils]
import project/model
import project/modules/loader
import pipeline/options
import tooling/compiler_service
import hir/reachability
import semantic/effects/suspension/inference
import backend/nim/toolchain/compiler as nimCompiler

const
  fixture = "tests/integration/private_helpers/module.yaml"
  trust = @["helper_example.helper"]

## Replace main for negative cases without changing the fixture on disk.
proc withMain(code: string): EidoProject =
  result = loadModuleProject(fixture, ptExecutable)
  for source in result.sources.mitems:
    if source.path.endsWith("Main.eido"): source.text = code

suite "Typed private helper generation":
  test "private functions are typed, reachable, evaluate captures once and preserve CPS under GC":
    let project = loadModuleProject(fixture, ptExecutable)
    let checked = checkProject(project, trust)
    for diagnostic in checked.diagnostics: checkpoint(diagnostic.message)
    require checked.success
    let helpers = checked.program.functions.filterIt(it.compilerPrivate)
    check helpers.len >= 7
    check helpers.allIt(it.sourceName.startsWith("@typed_helper_"))
    var seeds: seq[CallableKey]
    var taskEntry: seq[CallableKey]
    for cls in checked.program.classes:
      for meth in cls.methods:
        if cls.sourceName == "eido.stdlib.concurrency.Execution" and meth.sourceName == "sleep":
          seeds.add methodKey(meth.methodId)
        if cls.sourceName.endsWith(".SleepTask") and meth.sourceName == "run":
          taskEntry.add methodKey(meth.methodId)
    require seeds.len == 1
    require taskEntry.len == 1
    let suspension = inferSuspension(checked.program, seeds)
    check helpers.anyIt(suspension.maySuspend(it.functionId))
    check suspension.maySuspend(taskEntry[0])
    let reachable = reachableProgram(checked.program, preserveUser = true)
    check reachable.functions.filterIt(it.compilerPrivate).len < helpers.len
    let directory = createTempDir("eido-private-helper-", "")
    defer: removeDir(directory)
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    check "Syntax_privateFunction" notin source
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "63"

  test "private bodies cannot implicitly capture caller variables":
    let result = checkProject(withMain("function main() returns Int { var a = 1; return badCapture [a]; }"), trust)
    check not result.success
    check "explicit helper parameters" in result.diagnostics[0].message

  test "private parameter references cannot escape the helper recipe":
    let result = checkProject(withMain("function main() returns Int { return badLeak [1]; }"), trust)
    check not result.success
    check "outside private function body" in result.diagnostics[0].message

  test "nominal capture boundaries remain enforced":
    let result = checkProject(withMain("function main() returns Int { var b = Box<Int> { value = 1; }; var x = sameValue [b]; return 0; }"), trust)
    check not result.success
    check "scalar values" in result.diagnostics[0].message

  test "generated helper body is checked in the normal expected context":
    let result = checkProject(withMain("function main() returns Int { return sameValue [true]; }"), trust)
    check not result.success
    check "type mismatch" in result.diagnostics[0].message

  test "helper invocation cannot introduce an incompatible argument":
    let result = checkProject(withMain("function main() returns Int { return invokeInside [identity(0), true]; }"), trust)
    check not result.success
    check "type mismatch" in result.diagnostics[0].message

  test "private calls do not bypass transitive contract effect checks":
    let result = checkProject(withMain("function main() returns Int { require { invokeInside [slow(0), 1] >= 0; } return 0; }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "effectful function" in result.diagnostics[0].message
