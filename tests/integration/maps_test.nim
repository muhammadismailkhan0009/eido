import std/[os, osproc, strutils, unittest, tempfiles]
import project/model
import project/modules/loader
import pipeline/options
import tooling/compiler_service
import backend/nim/toolchain/compiler
const fixture = "tests/integration/maps/module.yaml"

proc withMain(source: string): EidoProject =
  result = loadModuleProject(fixture, ptExecutable)
  for unit in result.sources.mitems:
    if unit.path.endsWith("/Main.eido") and unit.moduleName == "maps_fixture":
      unit.text = source

proc runProject(project: EidoProject, policy = DefaultMemoryPolicy): tuple[output: string, exitCode: int] =
  let generated = compileProject(project, CompilationOptions(memoryPolicy: policy))
  let directory = createTempDir("eido-maps-", "")
  defer: removeDir(directory)
  let executable = directory / ("fixture" & ExeExt)
  compileWithNim(generated, executable)
  execCmdEx(quoteShell(executable))

suite "Maps and default key semantics":
  test "map factories, collisions, churn, resizing, custom keys, merge, cursors, external implementation":
    let result = runProject(loadModuleProject(fixture, ptExecutable))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "0"

  test "rejects unsupported managed-reference and optional elements":
    for source in [
        "function main() returns Int { var m = HashMaps<Int,Account>.operations.create(); return 0; }",
        "function main() returns Int { var m = HashMaps<Account,Int>.operations.create(); return 0; }",
        "function main() returns Int { var m = HashMaps<Int,Int?>.operations.create(); return 0; }"]:
      let result = checkProject(withMain(source))
      check not result.success

  test "default hashing utilities are reusable without a collection":
    let result = runProject(withMain("""
      function main() returns Int {
        if (Hash<Int>.operations.hash(123) != Hash<Int>.operations.hash(123)) { return 1; }
        if (not Equality<String>.operations.equal("hello","hel"+"lo")) { return 2; }
        if (Hash<String>.operations.hash("hello") != Hash<String>.operations.hash("hel"+"lo")) { return 3; }
        return 0;
      }
    """))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "0"

  test "custom representation requires explicit key policy before allocating":
    let result = runProject(withMain("function main() returns Int { var m = HashMaps<KeyBits,Int>.operations.create(); m.release(); return 0; }"))
    check result.exitCode != 0
    check "no default hash/equality" in result.output

  test "released maps reject access":
    let result = runProject(withMain("function main() returns Int { var m = HashMaps<Int,Int>.operations.create(); m.release(); return m.size(); }"))
    check result.exitCode != 0
    check "available" in result.output

  test "double release is rejected":
    let result = runProject(withMain("function main() returns Int { var m = HashMaps<Int,Int>.operations.create(); m.release(); m.release(); return 0; }"))
    check result.exitCode != 0
    check "available" in result.output

  test "cursor access before next is rejected":
    let result = runProject(withMain("function main() returns Int { var m = HashMaps<Int,Int>.operations.create(); var c = m.entries(); return c.key(); }"))
    check result.exitCode != 0
    check "positioned" in result.output

  test "cursor invalidation after replacement":
    let result = runProject(withMain("function main() returns Int { var m = HashMaps<Int,Int>.operations.create(); m.put(1,2); var c = m.entries(); c.next(); m.put(1,3); return c.value(); }"))
    check result.exitCode != 0
    check "valid" in result.output

  test "cursor invalidation after release":
    let result = runProject(withMain("function main() returns Int { var m = HashMaps<Int,Int>.operations.create(); var c = m.entries(); m.release(); c.next(); return 0; }"))
    check result.exitCode != 0
    check "valid" in result.output

  test "negative initial capacity is rejected":
    let result = runProject(withMain("function main() returns Int { var m = HashMaps<Int,Int>.operations.withCapacity(-1); m.release(); return 0; }"))
    check result.exitCode != 0
    check "create" in result.output

  test "merge callbacks cannot invalidate a slot and then write to freed storage":
    let result = runProject(withMain("""
      function main() returns Int {
        var m = HashMaps<Int,Int>.operations.create();
        set MapHolder.operations.active = m;
        m.put(1,2);
        return m.merge(1,3,releaseDuringMerge);
      }
    """))
    check result.exitCode != 0
    check "unchanged" in result.output
