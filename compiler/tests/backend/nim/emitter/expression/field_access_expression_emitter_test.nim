import std/[strutils, unittest]
import support/compiler_test_support

suite "Field access expression emission":
  test "emits access from a class local":
    # Given
    let source = """
      class Point { behavior operations { Int x; } }
      function main() returns Int {
        var point = Point { operations.x = 10; };
        return point.operations.x;
      }
    """

    # When
    let generated = emitSource(source)

    # Then
    check "return eido_get_Point_x(eido_local_0_point)" in generated

  test "emits chained field access":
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
    let generated = emitSource(source)

    # Then
    check "return eido_get_Address_zip(eido_get_Employee_address(eido_local_0_employee))" in generated

  test "emits access directly from construction":
    # Given
    let source = """
      class Point { behavior operations { Int x; } }
      function main() returns Int {
        return Point { operations.x = 10; }.operations.x;
      }
    """

    # When
    let generated = emitSource(source)

    # Then
    check "return eido_get_Point_x(eidoMemoryTemporaryScope(eido_construct_Point(arg_eido_field_x = int64(10))))" in generated
