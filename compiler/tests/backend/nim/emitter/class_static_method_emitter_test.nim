import std/[strutils, unittest]
import support/compiler_test_support

suite "Inferred static method emission":
  test "emits no hidden receiver and calls through class semantics":
    # Given
    let source = """
      class Calculator {
        behavior operations {
          function add(Int left, Int right) returns Int {
            return left + right;
          }
        }
      }

      function main() returns Int {
        return Calculator.operations.add(20, 22);
      }
    """

    # When
    let generated = emitSource(source)

    # Then
    check "proc eido_method_0_Calculator_add(" in generated
    check "eido_class_Calculator" notin
      generated.split("proc eido_method_0_Calculator_add(")[1].split(")")[0]
    check "return eido_method_0_Calculator_add(int64(20), int64(22))" in generated

  test "keeps class-owned slots inline without compiler-initiated allocation":
    let source = """
      class Counter {
        behavior operations {
          Int Counter.count = 1;
          function increment() {
            set Counter.operations.count = Counter.operations.count + 1;
          }
        }
      }
      function main() returns Int {
        Counter.operations.increment();
        return Counter.operations.count;
      }
    """

    let generated = emitSource(source)

    check "var eido_class_state_Counter_count: int64" in generated
    check "eido_class_state_Counter_count = int64(1)" in generated
    check "eido_class_state_Counter_count = (eido_class_state_Counter_count + int64(1))" in generated
    check "eidoStorageAllocate" notin generated
    check "eidoStorageRead(eido_class_state_Counter_count" notin generated
    check "eidoStorageWrite(eido_class_state_Counter_count" notin generated
