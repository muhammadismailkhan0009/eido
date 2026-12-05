import std/unittest
import support/[compiler_test_support, feature_test_support]

suite "Optional execution":
  test "uses a present optional primitive inside exists":
    let source = """
      function maybe(Bool present) returns Int? {
        if (present) {
          return 42;
        }
        return none;
      }

      function main() returns Int {
        var value = maybe(true);
        if value exists {
          return value;
        }
        return 0;
      }
    """

    check runFeatureSource(source, "optional_present_int") == "42"

  test "preserves Storage-backed String handles through optional presence":
    let source = """
      function maybe() returns String? {
        return "hello";
      }

      function main() returns String {
        var value = maybe();
        if value exists {
          return value;
        }
        return "";
      }
    """

    check runFeatureSource(source, "optional_present_string") == "hello"

  test "skips an exists block for none":
    let source = """
      function maybe() returns Int? {
        return none;
      }

      function main() returns Int {
        var value = maybe();
        if value exists {
          return value;
        }
        return 7;
      }
    """

    check runFeatureSource(source, "optional_none_int") == "7"

  test "supports optional class fields without source-level unwrap":
    let source = """
      class Child {
        behavior operations {
          Int value;
        }
      }

      class Holder {
        behavior operations {
          Child? child;
        }
      }

      function main() returns Int {
        var holder = Holder {
          operations.child = Child { operations.value = 42; };
        };

        if holder.operations.child exists {
          return holder.operations.child.operations.value;
        }

        return 0;
      }
    """

    check runFeatureSource(source, "optional_class_field") == "42"

  test "supports nested optional field proofs":
    let source = """
      class City {
        behavior operations {
          Int code;
        }
      }

      class Address {
        behavior operations {
          City? city;
        }
      }

      class Employee {
        behavior operations {
          Address? address;
        }
      }

      function main() returns Int {
        var employee = Employee {
          operations.address = Address {
            operations.city = City { operations.code = 42; };
          };
        };

        if employee.operations.address exists {
          if employee.operations.address.operations.city exists {
            return employee.operations.address.operations.city.operations.code;
          }
        }

        return 0;
      }
    """

    check runFeatureSource(source, "optional_nested_fields") == "42"

suite "Optional validation":
  test "rejects member access on an unproven optional":
    let source = """
      class User { behavior operations { Int id; } }

      function maybe() returns User? {
        return User { operations.id = 1; };
      }

      function main() returns Int {
        var user = maybe();
        return user.operations.id;
      }
    """

    expect ValueError:
      discard analyzeSource(source)
