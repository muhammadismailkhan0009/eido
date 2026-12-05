import std/[os, osproc, strutils, unittest, tempfiles]
import project/model
import project/modules/loader
import pipeline/options
import tooling/compiler_service
import backend/nim/toolchain/compiler as nimCompiler

const fixture = "tests/integration/value_representations/module.yaml"

proc withMain(source: string): EidoProject =
  result = loadModuleProject(fixture, ptExecutable)
  for unit in result.sources.mitems:
    if unit.path.endsWith("/Main.eido") and unit.moduleName == "value_representations":
      unit.text = source

proc runProject(project: EidoProject, policy = DefaultMemoryPolicy): tuple[output: string, exitCode: int] =
  let generated = compileProject(project, CompilationOptions(memoryPolicy: policy))
  let directory = createTempDir("eido-values-", "")
  defer: removeDir(directory)
  let executable = directory / ("fixture" & ExeExt)
  nimCompiler.compileWithNim(generated, executable)
  execCmdEx(quoteShell(executable))

suite "Value representations":
  test "existing primitive conversions and raw bit storage":
    let result = runProject(loadModuleProject("tests/integration/value_foundations/module.yaml", ptExecutable))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "0"
  test "scalar representations, custom operations, packed storage and class layouts":
    let result = runProject(loadModuleProject(fixture, ptExecutable))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "0"
  test "unsupported float representation is rejected":
    var project = loadModuleProject(fixture, ptExecutable)
    for unit in project.sources.mitems:
      if unit.path.endsWith("/Float3.eido"):
        unit.text = "class Float3 { representation { var shape = Representation.create(); shape.floatingPoint(2, 2); return shape; } }"
    let result = checkProject(project)
    check not result.success
    check "does not support" in result.diagnostics[0].message
  test "mixed nominal integer types and unbound opaque arithmetic are rejected":
    for source in [
        "function main() returns Int { var a = Convert<Int, UInt3>.operations.exact(1); var b = Convert<Int, UInt6>.operations.exact(1); var c = a + b; return 0; }",
        "function main() returns Int { var a = Bits<Float3>.operations.fromBits(1); var b = a + a; return 0; }"]:
      check not checkProject(withMain(source)).success
  test "checked arithmetic overflow traps":
    let result = runProject(withMain("function main() returns Int { var a = Convert<Int, UInt6>.operations.exact(63); var b = Convert<Int, UInt6>.operations.exact(1); var c = a + b; return Convert<UInt6, Int>.operations.exact(c); }"))
    check result.exitCode != 0
  test "raw bit writes cannot cross logical capacity":
    let result = runProject(withMain("function main() returns Int { var raw = Storage<Byte>.memory.allocateBits(3); Storage<Byte>.memory.writeBit(raw, 3, true); return 0; }"))
    check result.exitCode != 0

  test "wide opaque values cannot silently truncate to the Int carrier":
    let result = checkProject(withMain("function main() returns Int { var v = Bits<Wide130>.operations.fromBits(1); return Bits<Wide130>.operations.toBits(v); }"))
    check not result.success
  test "duplicate custom conversions fail even without a call":
    var project = loadModuleProject(fixture, ptExecutable)
    for unit in project.sources.mitems:
      if unit.path.endsWith("/Float3.eido"):
        unit.text = unit.text.replace("shape.conversion(\"exact\", \"fromInteger\");", "shape.conversion(\"exact\", \"fromInteger\"); shape.conversion(\"exact\", \"fromInteger\");")
    let result = checkProject(project)
    check not result.success
    check "duplicate representation conversion" in result.diagnostics[0].message
  test "inline value methods and selected layouts work without an object memory policy":
    let result = runProject(loadModuleProject("tests/integration/value_only/module.yaml", ptExecutable), NoMemoryPolicy)
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "42"
