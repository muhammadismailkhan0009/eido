import std/[os, osproc, strutils, unittest, tempfiles, sequtils]
import project/model
import project/modules/loader
import pipeline/options
import tooling/compiler_service
import semantic/effects/suspension/inference
import backend/nim/toolchain/compiler as nimCompiler

const
  fixture = "tests/integration/lambda_syntax/module.yaml"
  trust = @["lambda_example.lambdas"]

## Replace the entry without editing the checked-in fixture.
proc withMain(code: string): EidoProject =
  result = loadModuleProject(fixture, ptExecutable)
  for source in result.sources.mitems:
    if source.path.endsWith("Main.eido"): source.text = code

suite "Scoped lambda syntax":
  test "library-defined lexical lambdas, explicit captures and CPS under GC":
    let project = loadModuleProject(fixture, ptExecutable)
    let checked = checkProject(project, trust)
    for diagnostic in checked.diagnostics: checkpoint(diagnostic.message)
    require checked.success
    let adapters = checked.program.classes.filterIt(it.compilerPrivate)
    check adapters.len >= 7
    var seeds: seq[CallableKey]
    for cls in checked.program.classes:
      for meth in cls.methods:
        if cls.sourceName == "eido.stdlib.concurrency.Execution" and meth.sourceName == "sleep":
          seeds.add methodKey(meth.methodId)
    require seeds.len == 1
    let suspension = inferSuspension(checked.program, seeds)
    check adapters.anyIt(suspension.maySuspend(it.methods[0].methodId))
    check checked.program.functions.anyIt(it.compilerPrivate and suspension.maySuspend(it.functionId))
    let directory = createTempDir("eido-lambda-", "")
    defer: removeDir(directory)
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy, trustedSyntaxModules: trust))
    check "Syntax_scopedAdapter" notin source
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "113"

  test "outer locals must be captured explicitly":
    let result = checkProject(withMain("function main() returns Int { var offset = 2; return useOperation(lambda (x) => x + offset); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "explicit scoped capture" in result.diagnostics[0].message

  test "duplicate lexical bindings fail before elaboration":
    let result = checkProject(withMain("function main() returns Int { return useOperation(lambda [x = 1] (x) => x); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "duplicate scoped binding" in result.diagnostics[0].message

  test "wrong parameter count is rejected":
    let result = checkProject(withMain("function main() returns Int { return useOperation(lambda (x, y) => x + y); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "parameter count" in result.diagnostics[0].message

  test "return type follows the contextual callable signature":
    let result = checkProject(withMain("function main() returns Int { return apply(lambda (x) => true, 1); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "type mismatch" in result.diagnostics[0].message

  test "capturing lambdas require a managed interface representation":
    let result = checkProject(withMain("function main() returns Int { return apply(lambda [offset = 2] (x) => x + offset, 1); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "capturing scoped expressions require an expected interface" in result.diagnostics[0].message

  test "class capture requires explicit copy or ref":
    let result = checkProject(withMain("function main() returns Int { var c = Counter { operations.value = 1; }; return useOperation(lambda [counter = c] (x) => counter.value + x); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "explicit copy or ref" in result.diagnostics[0].message

  test "no contextual type cannot infer a lambda signature":
    let result = checkProject(withMain("function main() returns Int { var f = lambda (x) => x + 1; return 0; }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "expected function or interface type" in result.diagnostics[0].message

  test "void noncapturing lambda must have a callable body":
    let result = checkProject(withMain("function main() returns Int { invokeVoid(lambda (x) => x + 1, 1); return 0; }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "void scoped function requires a callable body" in result.diagnostics[0].message

  test "captured Storage is rejected by normal ownership rules":
    let result = checkProject(withMain("function main() returns Int { var buffer = Storage<Byte>.memory.allocate(1); return useOperation(lambda [b = ref buffer] (x) => x); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "Storage values cannot be copied or aliased" in result.diagnostics[0].message

  test "untrusted scoped libraries are not executed":
    let result = checkProject(loadModuleProject(fixture, ptExecutable))
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "explicit trust" in result.diagnostics[0].message
