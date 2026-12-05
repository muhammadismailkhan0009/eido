import std/[strutils, unittest]
import support/compiler_test_support
import tooling/hover_service

suite "Semantic hover tooling":
  test "returns inferred local type from typed HIR":
    let source = """
      function main() returns Int {
        var value = 41;
        return value + 1;
      }
    """
    let program = analyzeSource(source)
    let offset = source.rfind("value +")

    let hover = hoverInfoAt(program, "", offset)

    check hover.found
    check hover.contents == "value: Int"

  test "returns field type at field access":
    let source = """
      class Box {
        behavior operations {
          Int value;
        }
      }

      function main() returns Int {
        var box = Box { operations.value = 42; };
        return box.operations.value;
      }
    """
    let program = analyzeSource(source)
    let offset = source.rfind("value;")

    let hover = hoverInfoAt(program, "", offset)

    check hover.found
    check hover.contents == "value: Int"


  test "returns contextual result type inside ensure":
    let source = """
      function checked(Int value) returns Int {
        return value;
        ensure { result > 0; }
      }
      function main() {}
    """
    let program = analyzeSource(source)
    let offset = source.rfind("result >")

    let hover = hoverInfoAt(program, "", offset)

    check hover.found
    check hover.contents == "result: Int"


  test "returns contextual result type inside interface ensure":
    let source = """
      interface Checked {
        function value(Int input) returns Int {
          require { input >= 0; }
          ensure { result >= input; }
        }
      }
      function main() {}
    """
    let program = analyzeSource(source)
    let offset = source.rfind("result >=")

    let hover = hoverInfoAt(program, "", offset)

    check hover.found
    check hover.contents == "result: Int"
