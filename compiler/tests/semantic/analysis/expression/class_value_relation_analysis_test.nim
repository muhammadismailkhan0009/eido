import std/unittest
import hir/expressions
import support/compiler_test_support

suite "Class copy/ref semantics":
  test "resolves explicit copy and ref local bindings":
    let source = """
      class Account { behavior operations { Int balance; } }
      function main() {
        var account = Account { operations.balance = 100; };
        var detached = copy account;
        var alias = ref account;
      }
    """

    let body = analyzeSource(source).functions[0].body

    check body[1].initializer.kind == hekClassRelation
    check body[1].initializer.classRelationKind == hcvrCopy
    check body[2].initializer.kind == hekClassRelation
    check body[2].initializer.classRelationKind == hcvrRef

  test "rejects bare binding from an existing class value":
    let source = """
      class Account { behavior operations { Int balance; } }
      function main() {
        var account = Account { operations.balance = 100; };
        var other = account;
      }
    """

    expect ValueError:
      discard analyzeSource(source)

  test "rejects copy and ref for primitive values":
    let copied = """
      function main() {
        var value = 10;
        var other = copy value;
      }
    """
    let aliased = """
      function main() {
        var value = 10;
        var other = ref value;
      }
    """

    expect ValueError:
      discard analyzeSource(copied)
    expect ValueError:
      discard analyzeSource(aliased)

  test "rejects copy or ref around callable results":
    let source = """
      class Account { behavior operations { Int balance; } }
      function create() returns Account {
        return Account { operations.balance = 100; };
      }
      function main() {
        var account = copy create();
      }
    """

    expect ValueError:
      discard analyzeSource(source)

  test "requires copy or ref for existing class construction fields":
    let bare = """
      class Account { behavior operations { Int balance; } }
      class Order { behavior operations { Account account; } }
      function main() {
        var account = Account { operations.balance = 100; };
        var order = Order { operations.account = account; };
      }
    """
    let explicit = """
      class Account { behavior operations { Int balance; } }
      class Pair { behavior operations { Account shared; Account detached; } }
      function main() {
        var account = Account { operations.balance = 100; };
        var pair = Pair {
          operations.shared = ref account;
          operations.detached = copy account;
        };
      }
    """

    expect ValueError:
      discard analyzeSource(bare)
    discard analyzeSource(explicit)

  test "rejects copy or ref as call arguments":
    let copied = """
      class Account { behavior operations { Int balance; } }
      function consume(Account account) {}
      function main() {
        var account = Account { operations.balance = 100; };
        consume(copy account);
      }
    """
    let aliased = """
      class Account { behavior operations { Int balance; } }
      class Consumer { behavior operations { function consume(Account account) {} } }
      function main() {
        var account = Account { operations.balance = 100; };
        var consumer = Consumer {};
        consumer.operations.consume(ref account);
      }
    """

    expect ValueError:
      discard analyzeSource(copied)
    expect ValueError:
      discard analyzeSource(aliased)
