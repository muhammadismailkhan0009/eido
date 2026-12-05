import std/unittest
import support/[compiler_test_support, feature_test_support]

suite "Class field access execution":
  test "reads a primitive field from a class local":
    # Given
    let source = """
      class Point { behavior operations { Int x; } }

      function main() returns Int {
        var point = Point { operations.x = 10; };
        return point.operations.x;
      }
    """

    # When
    let output = runFeatureSource(source, "class_field_read")

    # Then
    check output == "10"

  test "reads through a nested class field chain":
    # Given
    let source = """
      class Address { behavior operations { Int zip; } }
      class Employee { behavior operations { Address address; } }

      function main() returns Int {
        var employee = Employee {
          operations.address = Address { operations.zip = 54000; };
        };
        return employee.operations.address.operations.zip;
      }
    """

    # When
    let output = runFeatureSource(source, "class_field_nested_read")

    # Then
    check output == "54000"

  test "field access participates in ordinary expressions":
    # Given
    let source = """
      class Point { behavior operations { Int x; } }

      function main() returns Int {
        var point = Point { operations.x = 10; };
        return point.operations.x + 2;
      }
    """

    # When
    let output = runFeatureSource(source, "class_field_expression")

    # Then
    check output == "12"

  test "reads directly from a fresh construction":
    # Given
    let source = """
      class Point { behavior operations { Int x; } }

      function main() returns Int {
        return Point { operations.x = 10; }.operations.x;
      }
    """

    # When
    let output = runFeatureSource(source, "class_field_direct_construct")

    # Then
    check output == "10"


  test "class-owned state is shared while instance state stays per object":
    let source = """
      class Counter {
        behavior operations {
          Int value;
          Int Counter.count = 0;

          function increment() {
            set self.operations.value = self.operations.value + 1;
            set Counter.operations.count = Counter.operations.count + 1;
          }
        }
      }

      function main() returns Int {
        var first = Counter { operations.value = 0; };
        var second = Counter { operations.value = 0; };
        first.operations.increment();
        second.operations.increment();
        return first.operations.value + second.operations.value + Counter.operations.count;
      }
    """

    check runFeatureSource(source, "class_owned_state") == "4"

  test "class-owned managed state remains a permanent GC root":
    let source = """
      class Box { behavior operations { Int value; } }
      class Registry {
        behavior operations {
          Box Registry.current = Box { operations.value = 41; };

          function replace() {
            set Registry.operations.current = Box {
              operations.value = Registry.operations.current.operations.value + 1;
            };
          }
        }
      }

      function main() returns Int {
        Registry.operations.replace();
        for (var i = 0; i < 160; set i = i + 1) {
          var temporary = Box { operations.value = i; };
        }
        return Registry.operations.current.operations.value;
      }
    """

    check runFeatureSource(source, "class_owned_managed_root") == "42"

  test "class-owned interface state keeps its concrete receiver alive":
    let source = """
      interface ValueSource {
        function value() returns Int;
      }
      class NumberSource implements ValueSource {
        behavior operations {
          Int amount;
          function value() returns Int { return self.operations.amount; }
        }
      }
      class Registry {
        behavior operations {
          ValueSource Registry.source = NumberSource { operations.amount = 73; };
        }
      }

      function main() returns Int {
        for (var i = 0; i < 160; set i = i + 1) {
          var temporary = NumberSource { operations.amount = i; };
        }
        return Registry.operations.source.value();
      }
    """

    check runFeatureSource(source, "class_owned_interface_root") == "73"

  test "explicit ref into class-owned state remains rooted after the caller exits":
    let source = """
      class Box { behavior operations { Int value; } }
      class Registry {
        behavior operations {
          Box Registry.current = Box { operations.value = 0; };
          function remember(Box value) {
            set Registry.operations.current = ref value;
          }
        }
      }

      function install() {
        var value = Box { operations.value = 42; };
        Registry.operations.remember(value);
      }

      function main() returns Int {
        install();
        for (var i = 0; i < 160; set i = i + 1) {
          var temporary = Box { operations.value = i; };
        }
        return Registry.operations.current.operations.value;
      }
    """

    check runFeatureSource(source, "class_owned_ref_root") == "42"

suite "Class field access validation":
  test "rejects unknown fields and primitive receivers":
    # Given
    let unknown = """
      class Point { behavior operations { Int x; } }
      function main() {
        var point = Point { operations.x = 10; };
        var value = point.y;
      }
    """
    let primitive = """
      function main() {
        var count = 10;
        var value = count.x;
      }
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(unknown)
    expect ValueError:
      discard analyzeSource(primitive)


  test "keeps class-owned and instance field access explicit":
    let classThroughSelf = """
      class Counter {
        behavior operations {
          Int value;
          Int Counter.count = 0;
          function invalid() returns Int {
            return self.operations.count;
          }
        }
      }
      function main() {}
    """
    let instanceThroughClass = """
      class Counter { behavior operations { Int value; } }
      function main() returns Int {
        return Counter.operations.value;
      }
    """

    expect ValueError:
      discard analyzeSource(classThroughSelf)
    expect ValueError:
      discard analyzeSource(instanceThroughClass)

suite "Class field access representation boundaries":
  test "class-valued field access cannot create an implicit alias or copy":
    # Given
    let source = """
      class Address { behavior operations { Int zip; } }
      class Employee { behavior operations { Address address; } }

      function main() {
        var employee = Employee {
          operations.address = Address { operations.zip = 54000; };
        };
        var address = employee.operations.address;
      }
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(source)

  test "class-valued field access cannot be reassigned implicitly":
    # Given
    let source = """
      class Marker {}
      class Box { behavior operations { Marker marker; } }

      function main() {
        var first = Box { operations.marker = Marker {}; };
        var second = Marker {};
        set second = first.operations.marker;
      }
    """

    # When / Then
    expect ValueError:
      discard analyzeSource(source)

  test "class-owned class relationships require explicit copy or ref":
    let source = """
      class Box { behavior operations { Int value; } }
      class Registry {
        behavior operations {
          Box Registry.current = Box { operations.value = 0; };
          function remember(Box value) {
            set Registry.operations.current = value;
          }
        }
      }
      function main() {}
    """

    expect ValueError:
      discard analyzeSource(source)
