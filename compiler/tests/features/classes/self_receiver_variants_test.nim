import std/unittest
import support/[compiler_test_support, feature_test_support]

suite "Self receiver execution":
  test "reads and mutates own field through self":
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
        return account.operations.withdraw(30);
      }
    """

    let output = runFeatureSource(source, "self_field_read_set")

    check output == "70"

  test "calls another method on the current instance through self":
    let source = """
      class Account {
        behavior operations {
          Int balance;
          function value() returns Int {
            return self.operations.balance;
          }

          function inspect() returns Int {
            return self.operations.value();
          }
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 42; };
        return account.operations.inspect();
      }
    """

    let output = runFeatureSource(source, "self_method_call")

    check output == "42"

  test "self method remains distinct from same named top level function":
    let source = """
      class Account {
        behavior operations {
          Int code;
          function value() returns Int { return self.operations.code; }

          function inspect() returns Int {
            return self.operations.value();
          }
        }
      }

      function value() returns Int { return 99; }

      function main() returns Int {
        var account = Account { operations.code = 1; };
        return account.operations.inspect();
      }
    """

    let output = runFeatureSource(source, "self_method_vs_top_level")

    check output == "1"

suite "Self receiver rejection":
  test "rejects unqualified own field access":
    let source = """
      class Account {
        behavior operations {
          Int balance;
          function value() returns Int {
            return balance;
          }
        }
      }
      function main() {}
    """

    expect ValueError:
      discard analyzeSource(source)
  test "rejects self outside an instance method":
    let source = """
      class Account { behavior operations { Int balance; } }

      function main() returns Int {
        var account = Account { operations.balance = 1; };
        return self.balance;
      }
    """

    expect ValueError:
      discard analyzeSource(source)

suite "Self receiver call separation":
  test "bare same named call remains a top level function call":
    let source = """
      class Account {
        behavior operations {
          Int marker;
          function value() returns Int { return 1; }

          function inspect() returns Int {
            return value() + (self.operations.marker - self.operations.marker);
          }
        }
      }

      function value() returns Int { return 99; }

      function main() returns Int {
        var account = Account { operations.marker = 1; };
        return account.operations.inspect();
      }
    """

    let output = runFeatureSource(source, "bare_call_top_level")

    check output == "99"
