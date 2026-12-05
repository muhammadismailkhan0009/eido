import std/unittest
import support/compiler_test_support

suite "Class-valued method return flow":
  test "allows bare binding from a detached method result":
    let source = """
      class Account {
        behavior operations {
          Int balance;

          function snapshot() returns Account {
            var detached = copy self;
            return detached;
          }
        }
      }

      function main() {
        var account = Account { operations.balance = 100; };
        var snapshot = account.operations.snapshot();
      }
    """

    discard analyzeSource(source)

  test "rejects copy/ref around method results":
    let copied = """
      class Account {
        behavior operations {
          Int balance;
          function snapshot() returns Account {
            var detached = copy self;
            return detached;
          }
        }
      }
      function main() {
        var account = Account { operations.balance = 100; };
        var snapshot = copy account.snapshot();
      }
    """
    let aliased = """
      class Account {
        behavior operations {
          Int balance;
          function snapshot() returns Account {
            var detached = copy self;
            return detached;
          }
        }
      }
      function main() {
        var account = Account { operations.balance = 100; };
        var snapshot = ref account.snapshot();
      }
    """

    expect ValueError:
      discard analyzeSource(copied)
    expect ValueError:
      discard analyzeSource(aliased)
