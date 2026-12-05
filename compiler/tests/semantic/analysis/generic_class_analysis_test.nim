import std/[unittest, sequtils]
import types/model
import support/compiler_test_support

suite "Generic class semantics":
  test "specializes a generic class to the concrete type argument":
    # Given
    let source = """
      class Box<T> {
        behavior operations {
          T value;
        }
      }

      function main() {
        var box = Box<Int> { operations.value = 42; };
      }
    """

    # When
    let program = analyzeSource(source)
    let userClasses = program.classes.filterIt(not it.span.embeddedSdk)

    # Then
    check userClasses.len == 1
    check userClasses[0].typ == classType("Box<Int>")
    check userClasses[0].fields[0].typ == etInt

  test "specializes nested and multiple type arguments":
    # Given
    let source = """
      class Pair<A, B> {
        behavior operations {
          A first;
          B second;
        }
      }

      class Box<T> {
        behavior operations {
          T value;
        }
      }

      function main() {
        var value = Box<Pair<String, Int>> {
          operations.value = Pair<String, Int> {
            operations.first = "age";
            operations.second = 42;
          };
        };
      }
    """

    # When
    let program = analyzeSource(source)
    let userClasses = program.classes.filterIt(not it.span.embeddedSdk)

    # Then
    check userClasses.len == 2
    check userClasses[0].typ == classType("Pair<String,Int>") or
      userClasses[1].typ == classType("Pair<String,Int>")
    check userClasses[0].typ == classType("Box<Pair<String,Int>>") or
      userClasses[1].typ == classType("Box<Pair<String,Int>>")

  test "rejects raw and wrong-arity generic class usage":
    # Given
    let rawSource = """
      class Box<T> { behavior operations { T value; } }
      function main() {
        var box = Box { operations.value = 1; };
      }
    """
    let wrongArity = """
      class Pair<A, B> { behavior operations { A first; B second; } }
      function main() {
        var pair = Pair<Int> { operations.first = 1; operations.second = 2; };
      }
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(rawSource)
    expect ValueError:
      discard analyzeSource(wrongArity)

  test "rejects duplicate generic type parameter names":
    # Given
    let source = """
      class Pair<T, T> {
        behavior operations {
          T first;
          T second;
        }
      }
      function main() {}
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(source)

suite "Generic template validation":
  test "validates unknown member types even when a generic class is unused":
    # Given
    let source = """
      class Box<T> {
        behavior operations {
          Missing value;
        }
      }

      function main() {}
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(source)

  test "concrete class arguments retain ordinary class-return identity rules":
    # Given
    let source = """
      class Account {
        behavior operations {
          Int balance;
        }
      }

      class Box<T> {
        behavior operations {
          T value;

          function get() returns T {
            return self.operations.value;
          }
        }
      }

      function main() {
        var account = Account { operations.balance = 10; };
        var box = Box<Account> { operations.value = ref account; };
      }
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(source)
