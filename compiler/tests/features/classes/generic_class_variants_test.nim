import std/unittest
import support/[compiler_test_support, feature_test_support]

suite "Generic class execution":
  test "specializes an instance method for a primitive type":
    let source = """
      class Box<T> {
        behavior operations {
          T value;

          function plus(Int amount) returns Int {
            return self.operations.value + amount;
          }
        }
      }

      function main() returns Int {
        var box = Box<Int> { operations.value = 40; };
        return box.operations.plus(2);
      }
    """

    check runFeatureSource(source, "generic_box_int") == "42"

  test "supports multiple and nested generic applications":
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

      function main() returns Int {
        var box = Box<Pair<String, Int>> {
          operations.value = Pair<String, Int> {
            operations.first = "age";
            operations.second = 42;
          };
        };
        return box.operations.value.operations.second;
      }
    """

    check runFeatureSource(source, "generic_nested") == "42"

  test "specializes generic dependencies transitively":
    let source = """
      class Box<T> {
        behavior operations {
          T value;
        }
      }

      class Holder<T> {
        behavior operations {
          Box<T> box;
        }
      }

      function main() returns Int {
        var holder = Holder<Int> {
          operations.box = Box<Int> { operations.value = 42; };
        };
        return holder.operations.box.operations.value;
      }
    """

    check runFeatureSource(source, "generic_transitive") == "42"

  test "supports more than two generic parameters":
    let source = """
      class Triple<A, B, C> {
        behavior operations {
          A first;
          B second;
          C third;
        }
      }

      function main() returns Int {
        var triple = Triple<String, Bool, Int> {
          operations.first = "value";
          operations.second = true;
          operations.third = 42;
        };
        return triple.operations.third;
      }
    """

    check runFeatureSource(source, "generic_three_parameters") == "42"

  test "supports class-qualified static methods on a specialization":
    let source = """
      class Box<T> {
        behavior operations {
          T value;

          function create(T item) returns Box<T> {
            return Box<T> { operations.value = item; };
          }
        }
      }

      function main() returns Int {
        var box = Box<Int>.operations.create(42);
        return box.operations.value;
      }
    """

    check runFeatureSource(source, "generic_static_factory") == "42"

  test "specialized class fields preserve copy and ref semantics":
    let source = """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) {
            set self.operations.balance = self.operations.balance - amount;
          }
          function value() returns Int {
            return self.operations.balance;
          }
        }
      }

      class Box<T> {
        behavior operations {
          T value;
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        var box = Box<Account> { operations.value = ref account; };
        var detached = copy box;
        detached.operations.value.operations.withdraw(30);
        return account.operations.value() * 1000 + detached.operations.value.operations.value();
      }
    """

    check runFeatureSource(source, "generic_class_copy") == "100070"

suite "Generic class validation":
  test "different specializations are distinct nominal types":
    let source = """
      class Box<T> { behavior operations { T value; } }

      function consume(Box<Int> box) returns Int {
        return box.operations.value;
      }

      function main() returns Int {
        var text = Box<String> { operations.value = "hello"; };
        return consume(text);
      }
    """

    expect ValueError:
      discard analyzeSource(source)

  test "generic functions remain outside the first generic slice":
    let source = """
      function identity<T>(T value) returns T {
        return value;
      }

      function main() returns Int {
        return identity(1);
      }
    """

    expect ValueError:
      discard analyzeSource(source)
