import std/[os, osproc, strutils, unittest]
import pipeline/[compiler, options, project_compiler]
import project/model
import support/project_fixture_support
import source/source_unit
import backend/nim/toolchain/compiler as nimCompiler

## Compiles Eido source through the real Nim toolchain and returns program stdout.
## Example: a main function returning 30 produces the text `30`.
proc runNative(source: string, caseName: string): string =
  let outputPath =
    getTempDir() / ("eido_" & caseName & "_" & $getCurrentProcessId())
  let generatedPath = outputPath & "_generated.nim"

  defer:
    if fileExists(outputPath):
      removeFile(outputPath)
    if fileExists(generatedPath):
      removeFile(generatedPath)

  nimCompiler.compileWithNim(compileProjectToNim(fixtureProject(source)), outputPath)
  execProcess(outputPath).strip()

## Compiles a multi-source Eido project through the real Nim toolchain and returns stdout.
## Example: main.eido can call a function declared in service.eido and execute as one native binary.
proc runNativeProject(project: EidoProject, caseName: string): string =
  let outputPath =
    getTempDir() / ("eido_" & caseName & "_" & $getCurrentProcessId())
  let generatedPath = outputPath & "_generated.nim"

  defer:
    if fileExists(outputPath):
      removeFile(outputPath)
    if fileExists(generatedPath):
      removeFile(generatedPath)

  nimCompiler.compileWithNim(compileProjectToNim(project), outputPath)
  execProcess(outputPath).strip()

suite "Compiler pipeline":
  test "rejects multiple outermost nominal declarations in standalone source":
    expect ValueError:
      discard compileToNim("""
        class Account {}
        interface Repository { function save(); }
        function main() {}
      """)

  test "compiles value-returning primitive representations to a native executable":
    # Given
    let source = """
      function boolValue() returns Bool { return true; }
      function byteValue() returns Byte { return 127; }
      function shortValue() returns Short { return 300; }
      function intValue() returns Int { return 2147483648; }
      function floatValue() returns Float { return 123456789.125; }
      function charValue() returns Char { return 'A'; }

      function main() returns Int {
        boolValue();
        byteValue();
        shortValue();
        floatValue();
        charValue();
        return intValue();
      }
    """

    # When
    let output = runNative(source, "primitive_results")

    # Then
    check output == "2147483648"

  test "compiles a zero result main to a native executable":
    # Given
    let source = """
      function ping() {}
      function main() {
        ping();
      }
    """

    # When
    let output = runNative(source, "zero_result")

    # Then
    check output == ""


  test "compiles multiple source units into one native executable":
    # Given
    let project = initProject(ptExecutable, @[
      initSourceUnit(0, "src/main.eido", """
        function main() returns Int {
          var account = Account { operations.balance = 42; };
          return read(account);
        }
      """),
      initSourceUnit(1, "src/account.eido", """
        class Account { behavior operations { Int balance; } }
      """),
      initSourceUnit(2, "src/functions.eido", """
        function read(Account account) returns Int { return account.operations.balance; }
      """)
    ])

    # When
    let output = runNativeProject(project, "multi_source")

    # Then
    check output == "42"

  test "native abnormal exit does not run ensure or mask the original failure":
    # Given
    let source = """
      function crash(Int divisor) returns Int {
        return 1 / divisor;
        ensure { false; }
      }

      function main() returns Int {
        return crash(0);
      }
    """
    let outputPath =
      getTempDir() / ("eido_ensure_abnormal_" & $getCurrentProcessId())
    let generatedPath = outputPath & "_generated.nim"
    defer:
      if fileExists(outputPath):
        removeFile(outputPath)
      if fileExists(generatedPath):
        removeFile(generatedPath)

    nimCompiler.compileWithNim(compileProjectToNim(fixtureProject(source)), outputPath)

    # When
    let execution = execCmdEx(outputPath)

    # Then
    check execution.exitCode != 0
    check "division by zero" in execution.output
    check "ensure contract failed" notin execution.output

  test "native invariant helper evaluation does not recurse":
    # Given
    let source = """
      class Account {
        invariant { self.operations.valid(); }
        behavior operations {
          Int balance;

          function valid() returns Bool { return self.operations.balance > 0; }
        }
      }
      function main() returns Int {
        var account = Account { operations.balance = 1; };
        return 7;
      }
    """

    # When
    let output = runNative(source, "invariant_helper_native")

    # Then
    check output == "7"

  test "native invariant fails immediately after own field mutation":
    # Given
    let source = """
      class Account {
        invariant { self.operations.balance > 0; }
        behavior operations {
          Int balance;

          function breakThenRepair() {
            set self.operations.balance = 0;
            set self.operations.balance = 1;
          }
        }
      }
      function main() {
        var account = Account { operations.balance = 1; };
        account.operations.breakThenRepair();
      }
    """
    let outputPath =
      getTempDir() / ("eido_invariant_mutation_" & $getCurrentProcessId())
    let generatedPath = outputPath & "_generated.nim"
    defer:
      if fileExists(outputPath):
        removeFile(outputPath)
      if fileExists(generatedPath):
        removeFile(generatedPath)

    nimCompiler.compileWithNim(compileProjectToNim(fixtureProject(source)), outputPath)

    # When
    let execution = execCmdEx(outputPath)

    # Then
    check execution.exitCode != 0
    check "invariant contract failed for class 'Account'" in execution.output


  test "native execution binds result across return paths":
    # Given
    let source = """
      function absolute(Int value) returns Int {
        if (value < 0) {
          return -value;
        }
        return value;
        ensure { result >= 0; }
      }

      function main() returns Int {
        return absolute(-5);
      }
    """

    # When
    let output = runNative(source, "ensure_result_native")

    # Then
    check output == "5"


  test "manual Storage substrate compiles with Nim memory management disabled":
    let source = """
      function main() returns Int {
        var raw = Storage<Byte>.memory.allocateRaw(4, 8);
        var ints = Storage<Int>.memory.view(raw, 0);
        Storage<Int>.memory.write(ints, 1, 73);
        var value = Storage<Int>.memory.read(ints, 1);
        Storage<Byte>.memory.release(raw);
        return value;
      }
    """
    let outputPath =
      getTempDir() / ("eido_storage_mmnone_" & $getCurrentProcessId())
    let generatedPath = outputPath & "_generated.nim"

    defer:
      if fileExists(outputPath):
        removeFile(outputPath)
      if fileExists(generatedPath):
        removeFile(generatedPath)

    nimCompiler.compileWithNim(
      compileToNim(
        source,
        CompilationOptions(memoryPolicy: NoMemoryPolicy)
      ),
      outputPath,
      memoryMode = "none"
    )
    check execProcess(outputPath).strip() == "73"


  test "String runtime executes through Storage with Nim memory management disabled":
    let source = """
      function main() returns Int {
        var value = "Ei" + "do";
        if (value == "Eido") { return 1; }
        return 0;
      }
    """
    let outputPath =
      getTempDir() / ("eido_string_mmnone_" & $getCurrentProcessId())
    let generatedPath = outputPath & "_generated.nim"

    defer:
      if fileExists(outputPath): removeFile(outputPath)
      if fileExists(generatedPath): removeFile(generatedPath)

    nimCompiler.compileWithNim(
      compileToNim(
        source,
        CompilationOptions(memoryPolicy: NoMemoryPolicy)
      ),
      outputPath,
      memoryMode = "none"
    )
    check execProcess(outputPath).strip() == "1"

  test "native String results are copied into Eido-owned storage at the ABI boundary":
    let source = """
      native function platformArgument(Int index) returns String;
      function main() returns String {
        return platformArgument(0);
      }
    """
    let outputPath =
      getTempDir() / ("eido_native_string_bridge_" & $getCurrentProcessId())
    let generatedPath = outputPath & "_generated.nim"

    defer:
      if fileExists(outputPath): removeFile(outputPath)
      if fileExists(generatedPath): removeFile(generatedPath)

    let generated = compileProjectToNim(fixtureProject(source))
    check "eido_string_from_native(eido_native_platformArgument" in generated
    nimCompiler.compileWithNim(generated, outputPath)
    let execution = execCmdEx(outputPath & " bridge-ok")
    check execution.exitCode == 0
    check execution.output.strip() == "bridge-ok"

  test "integer-only programs do not include the hidden String runtime":
    let generated = compileToNim("function main() returns Int { return 7; }")

    check "eido_string_allocate" notin generated
    check "eido_string_shutdown" notin generated
    check "StringRuntime" notin generated

  test "language runtime capabilities are injected independently":
    let stringGenerated = compileToNim(
      "function main() returns String { return \"text\"; }"
    )
    check "eido_string_allocate" in stringGenerated
    check "eido_copy_memo_begin" notin stringGenerated
    check "CopyRuntime" notin stringGenerated

    let copyGenerated = compileProjectToNim(fixtureProject("""
      class Box { behavior operations { Int value; } }
      function main() returns Int {
        var box = Box { operations.value = 7; };
        var detached = copy box;
        return detached.operations.value;
      }
    """))
    check "eido_copy_memo_begin" in copyGenerated
    check "eido_copy_memo_lookup" in copyGenerated
    check "eido_string_allocate" notin copyGenerated
    check "StringRuntime" notin copyGenerated
