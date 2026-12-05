import std/[os, osproc, strutils, unittest, tempfiles, sequtils]
import project/model
import project/modules/loader
import pipeline/options
import tooling/compiler_service
import semantic/effects/suspension/inference
import backend/nim/toolchain/compiler as nimCompiler

const
  fixture = "tests/integration/private_adapters/module.yaml"
  trust = @["adapter_example.adapter"]

## Use a different application body without changing the fixture.
proc withMain(code: string): EidoProject =
  result = loadModuleProject(fixture, ptExecutable)
  for source in result.sources.mitems:
    if source.path.endsWith("Main.eido"): source.text = code

suite "Typed private adapters":
  test "private interface implementations capture once and run under GC and CPS":
    let project = loadModuleProject(fixture, ptExecutable)
    let checked = checkProject(project, trust)
    for diagnostic in checked.diagnostics: checkpoint(diagnostic.message)
    require checked.success
    let adapters = checked.program.classes.filterIt(it.compilerPrivate)
    check adapters.len == 6
    check adapters.allIt(it.sourceName.startsWith("@typed_adapter_") and it.methods.len == 1)
    var seeds: seq[CallableKey]
    for cls in checked.program.classes:
      for meth in cls.methods:
        if cls.sourceName == "eido.stdlib.concurrency.Execution" and meth.sourceName == "sleep":
          seeds.add methodKey(meth.methodId)
    require seeds.len == 1
    let suspension = inferSuspension(checked.program, seeds)
    check adapters.anyIt(suspension.maySuspend(it.methods[0].methodId))
    let directory = createTempDir("eido-private-adapter-", "")
    defer: removeDir(directory)
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    check "Syntax_privateAdapter" notin source
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "100"

  test "adapter requires an expected interface":
    let result = checkProject(withMain("function main() returns Int { var a = addAdapter [1]; return 0; }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "expected interface" in result.diagnostics[0].message

  test "nominal field capture is rejected":
    let result = checkProject(withMain("function main() returns Int { return useOperation(addAdapter [Counter { operations.value = 1; }]); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "explicit copy or ref" in result.diagnostics[0].message

  test "invalid interface parameter index is rejected":
    let result = checkProject(withMain("function main() returns Int { return useOperation(badIndex [1]); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "unknown private adapter argument" in result.diagnostics[0].message

  test "raw caller expression cannot become a captured field":
    let result = checkProject(withMain("function main() returns Int { var a = 2; return useOperation(badRaw [a]); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "explicit helper parameters" in result.diagnostics[0].message

  test "method result must conform to the interface":
    let result = checkProject(withMain("function main() returns Int { return useOperation(constantAdapter [true]); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "type mismatch" in result.diagnostics[0].message

  test "generated adapter enforces inherited contracts":
    let project = withMain("function main() returns Int { var operation = makeOperation(1); return operation.apply(-1); }")
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    let directory = createTempDir("eido-private-adapter-contract-", "")
    defer: removeDir(directory)
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode != 0

  test "Storage cannot be captured by class reference":
    let result = checkProject(withMain("function main() returns Int { var buffer = Storage<Byte>.memory.allocate(1); return useOperation(addAdapter [ref buffer]); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "Storage values cannot be copied or aliased" in result.diagnostics[0].message

  test "generated adapter enforces inherited postconditions":
    let project = withMain("function main() returns Int { var operation = makeOperation(-1); return operation.apply(1); }")
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    let directory = createTempDir("eido-private-adapter-ensure-", "")
    defer: removeDir(directory)
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode != 0

  test "zero arity and contextual Byte arguments retain checked types":
    for code in [
      "function main() returns Int { return useOperation(callAdapter [byteValue(1)]); }",
      "function main() returns Int { return useOperation(callAdapter [nextValue()]); }"]:
      let result = checkProject(withMain(code), trust)
      for diagnostic in result.diagnostics: checkpoint(diagnostic.message)
      check result.success

  test "extracted existing class identity still requires explicit capture semantics":
    let result = checkProject(withMain("function main() returns Int { var counter = Counter { operations.value = 1; }; return useOperation(callAdapter [readCounter(counter)]); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "explicit copy or ref" in result.diagnostics[0].message

  test "argument index query rejects invalid child handles":
    let result = checkProject(withMain("function main() returns Int { return useOperation(badArgument [nextValue()]); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "invalid callable argument index" in result.diagnostics[0].message

  test "mixed extracted and direct captures execute once in original source order":
    let project = withMain("function main() returns Int { return useZeroOperation(mixedAdapter [subtract(nextValue(), nextValue()), nextValue()]) + Counter.operations.count + useZeroOperation(callAdapter [byteValue(1)]); }")
    let directory = createTempDir("eido-argument-captures-", "")
    defer: removeDir(directory)
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "9"

  test "void generated adapters capture arguments once and invoke ordinary effects":
    let project = withMain("function main() returns Int { return performEffect(callAdapter [recordValue(nextValue())]); }")
    let directory = createTempDir("eido-void-adapter-", "")
    defer: removeDir(directory)
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "3"

  test "library-defined spawn wraps ordinary functions without changing their signatures":
    let project = withMain("""
function main() returns Int {
    var options = RuntimeOptions.operations.defaults();
    options.operations.setComputeWorkers(1);
    var opened = Runtimes.operations.create(options);
    if opened.operations.runtime exists {
        var runtime = opened.operations.runtime;
        var task = Tasks<Int>.operations.cpu(runtime, spawn [calculate(nextValue(), nextValue())]);
        var other = Tasks<Int>.operations.cpu(runtime, spawn [slowCalculate(nextValue())]);
        var result = task.join();
        var second = other.join();
        if (runtime.shutdown() != 0) { return -1; }
        if result.operations.value exists {
            if second.operations.value exists {
                return result.operations.value + second.operations.value + Counter.operations.count;
            }
        }
    }
    return -2;
}
""")
    let directory = createTempDir("eido-spawn-ordinary-", "")
    defer: removeDir(directory)
    let source = compileProject(project, CompilationOptions(memoryPolicy: DefaultMemoryPolicy,
      trustedSyntaxModules: trust))
    let output = directory / ("app" & ExeExt)
    nimCompiler.compileWithNim(source, output)
    let result = execCmdEx(quoteShell(output))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "23"

  test "adapter result construction uses ordinary field and ownership validation":
    let project = withMain("""
function main() returns Int {
    var opened = Runtimes.operations.create(RuntimeOptions.operations.defaults());
    if opened.operations.runtime exists {
        var task = Tasks<Int>.operations.cpu(opened.operations.runtime, badResult [calculate(1, 2)]);
    }
    return 0;
}
""")
    let result = checkProject(project, trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "has no field 'operations.missing'" in result.diagnostics[0].message

  test "result constructor cannot fabricate a scalar or unrelated nominal type":
    let result = checkProject(withMain("function main() returns Int { return useOperation(badResult [1]); }"), trust)
    check not result.success
    checkpoint(result.diagnostics[0].message)
    check "requires a concrete class result" in result.diagnostics[0].message
