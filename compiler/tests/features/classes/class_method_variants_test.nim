import std/unittest
import support/[compiler_test_support, feature_test_support]

suite "Class method execution":
  test "method reads own field and combines it with a parameter":
    # Given
    let source = """
      class Account {
        behavior operations {
          Int balance;

          function remaining(Int amount) returns Int {
            return self.operations.balance - amount;
          }
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        return account.operations.remaining(20);
      }
    """

    # When
    let output = runFeatureSource(source, "method_field_parameter")

    # Then
    check output == "80"

  test "method body reuses locals and conditional control flow":
    # Given
    let source = """
      class Account {
        behavior operations {
          Int balance;

          function boundedRemaining(Int amount) returns Int {
            var remaining = self.operations.balance - amount;
            if (remaining < 0) {
              return 0;
            } else {
              return remaining;
            }
          }
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        return account.operations.boundedRemaining(120);
      }
    """

    # When
    let output = runFeatureSource(source, "method_control_flow")

    # Then
    check output == "0"

  test "zero-result instance method can be called as a statement":
    # Given
    let source = """
      class Marker {
        behavior operations {
          Bool active;

          function inspect() {
            var current = self.operations.active;
          }
        }
      }

      function main() {
        var marker = Marker { operations.active = true; };
        marker.operations.inspect();
      }
    """

    # When
    let output = runFeatureSource(source, "method_zero_result")

    # Then
    check output == ""

  test "method can call a top-level function":
    # Given
    let source = """
      class Account {
        behavior operations {
          Int balance;

          function doubled() returns Int {
            return twice(self.operations.balance);
          }
        }
      }

      function twice(Int value) returns Int {
        return value * 2;
      }

      function main() returns Int {
        var account = Account { operations.balance = 21; };
        return account.operations.doubled();
      }
    """

    # When
    let output = runFeatureSource(source, "method_top_level_call")

    # Then
    check output == "42"

  test "different classes may use the same inferred static method name":
    # Given
    let source = """
      class Left {
        behavior operations {
          function value() returns Int { return 10; }
        }
      }

      class Right {
        behavior operations {
          function value() returns Int { return 20; }
        }
      }

      function main() returns Int {
        return Left.operations.value() + Right.operations.value();
      }
    """

    # When
    let output = runFeatureSource(source, "method_same_name_different_classes")

    # Then
    check output == "30"

  test "method call resolves through a class-valued field":
    # Given
    let source = """
      class Account {
        behavior operations {
          Int balance;

          function value() returns Int {
            return self.operations.balance;
          }
        }
      }

      class Holder {
        behavior operations {
          Account account;

          function read() returns Int {
            return self.operations.account.operations.value();
          }
        }
      }

      function main() returns Int {
        var holder = Holder {
          operations.account = Account { operations.balance = 55; };
        };
        return holder.operations.read();
      }
    """

    # When
    let output = runFeatureSource(source, "method_nested_receiver")

    # Then
    check output == "55"

suite "Class method uniqueness":
  test "field names cannot collide with parameters or locals":
    # Given
    let parameterCollision = """
      class Account {
        behavior operations {
          Int amount;
          function withdraw(Int amount) returns Int { return amount; }
        }
      }
      function main() {}
    """
    let localCollision = """
      class Account {
        behavior operations {
          Int balance;
          function inspect() returns Int {
            var balance = 1;
            return self.operations.balance;
          }
        }
      }
      function main() {}
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(parameterCollision)
    expect ValueError:
      discard analyzeSource(localCollision)

  test "parameters locals and nested locals cannot shadow one another":
    # Given
    let parameterLocal = """
      class Account {
        behavior operations {
          function inspect(Int amount) returns Int {
            var amount = 1;
            return amount;
          }
        }
      }
      function main() {}
    """
    let nestedLocal = """
      class Account {
        behavior operations {
          function inspect() returns Int {
            var value = 1;
            if (true) {
              var value = 2;
            }
            return value;
          }
        }
      }
      function main() {}
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(parameterLocal)
    expect ValueError:
      discard analyzeSource(nestedLocal)

suite "Class method mutation":
  test "own primitive field may be mutated with set":
    # Given
    let source = """
      class Account {
        behavior operations {
          Int balance;

          function withdraw(Int amount) returns Int {
            set self.operations.balance = self.operations.balance - amount;
            return self.operations.balance;
          }
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        return account.operations.withdraw(25);
      }
    """

    # When
    let output = runFeatureSource(source, "method_set_own_field")

    # Then
    check output == "75"
