import std/unittest
import support/[compiler_test_support, feature_test_support]

suite "Inferred static method execution":
  test "self-free method executes through the class":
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
    let output = runFeatureSource(source, "static_method_class_call")

    # Then
    check output == "42"

  test "static method may call another static method through the class":
    # Given
    let source = """
      class Calculator {
        behavior operations {
          function twice(Int value) returns Int {
            return value * 2;
          }

          function fourTimes(Int value) returns Int {
            return Calculator.operations.twice(Calculator.operations.twice(value));
          }
        }
      }

      function main() returns Int {
        return Calculator.operations.fourTimes(5);
      }
    """

    # When
    let output = runFeatureSource(source, "static_method_static_call")

    # Then
    check output == "20"

  test "static factory returns a fresh class value":
    # Given
    let source = """
      class Point {
        behavior operations {
          Int x;
          Int y;

          function origin() returns Point {
            return Point { operations.x = 0; operations.y = 0; };
          }
        }
      }

      function main() returns Int {
        var point = Point.operations.origin();
        return point.operations.x + point.operations.y;
      }
    """

    # When
    let output = runFeatureSource(source, "static_method_factory")

    # Then
    check output == "0"

suite "Inferred static method call enforcement":
  test "instance syntax rejects a self-free method":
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
        var calculator = Calculator {};
        return calculator.operations.add(20, 22);
      }
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(source)

  test "class syntax rejects a self-dependent method":
    # Given
    let source = """
      class Account {
        behavior operations {
          Int balance;
          function value() returns Int { return self.operations.balance; }
        }
      }

      function main() returns Int {
        return Account.operations.value();
      }
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(source)

suite "Inferred static method additional execution":
  test "zero-result self-free method executes through the class":
    # Given
    let source = """
      class Marker {
        behavior operations {
          function inspect() {}
        }
      }

      function main() {
        Marker.operations.inspect();
      }
    """

    # When
    let output = runFeatureSource(source, "static_method_zero_result")

    # Then
    check output == ""

  test "class fields do not make a self-free method instance-bound":
    # Given
    let source = """
      class Account {
        behavior operations {
          Int balance;
          function defaultBalance() returns Int { return 0; }
        }
      }

      function main() returns Int {
        return Account.operations.defaultBalance();
      }
    """

    # When
    let output = runFeatureSource(source, "static_method_field_independent")

    # Then
    check output == "0"

  test "static keyword is not part of the class method syntax":
    # Given
    let source = """
      class Calculator {
        static function add(Int left, Int right) returns Int {
          return left + right;
        }
      }

      function main() {}
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(source)
