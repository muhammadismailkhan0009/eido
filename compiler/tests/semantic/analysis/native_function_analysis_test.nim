import std/unittest
import support/compiler_test_support
import types/[function_result, method_kind]

suite "Native function semantics":
  test "accepts primitive and String native signatures without Eido bodies":
    # Given
    let source = """
      native function platformArgumentCount() returns Int;
      native function platformArgument(Int index) returns String;
      native function platformWriteLine(String value);
      function main() { platformWriteLine(platformArgument(0)); }
    """

    # When
    let program = analyzeSource(source)

    # Then
    check program.functions[0].isNative
    check program.functions[0].result.kind == frSingle
    check program.functions[1].isNative
    check program.functions[2].isNative
    check not program.functions[3].isNative

  test "rejects class values across the native boundary":
    # Given
    let source = """
      class Account { behavior operations { Int balance; } }
      native function platformSave(Account account);
      function main() {}
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(source)

  test "rejects user Storage values across the native boundary":
    let parameterSource = """
      native function consume(Storage<Byte> storage);
      function main() {}
    """
    let resultSource = """
      native function acquire() returns Storage<Byte>;
      function main() {}
    """

    expect ValueError:
      discard analyzeSource(parameterSource)
    expect ValueError:
      discard analyzeSource(resultSource)

  test "rejects optional values across the native boundary":
    let parameterSource = """
      native function platformMaybe(Int? value);
      function main() {}
    """
    let resultSource = """
      native function platformMaybe() returns String?;
      function main() {}
    """

    expect ValueError:
      discard analyzeSource(parameterSource)
    expect ValueError:
      discard analyzeSource(resultSource)

  test "rejects native main as the executable entrypoint":
    # Given
    let source = "native function main();"

    # When / Then
    expect ValueError:
      discard analyzeSource(source)

  test "class-owned native function is a static method with no Eido body":
    # Given
    let source = """
      class Process {
        behavior operations {
          native function argumentCount() returns Int;
        }
      }
      function main() returns Int {
        return Process.operations.argumentCount();
      }
    """

    # When
    let program = analyzeSource(source)
    let nativeMethod = program.classes[0].methods[0]

    # Then
    check nativeMethod.isNative
    check nativeMethod.kind == mkStatic
    check nativeMethod.result.kind == frSingle

  test "class-owned native function rejects class values at ABI boundary":
    # Given
    let source = """
      class Account { behavior operations { Int balance; } }
      class NativeStore {
        behavior operations {
          native function save(Account account);
        }
      }
      function main() {}
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(source)
