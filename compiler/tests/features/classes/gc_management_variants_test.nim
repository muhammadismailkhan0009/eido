import std/unittest
import support/feature_test_support

suite "Managed GC execution":
  test "automatic collection preserves precise roots and traced child graphs":
    let output = runFeatureSource("""
      class Child {
        behavior operations {
          Int value;
        }
      }

      class Parent {
        behavior operations {
          Child child;
        }
      }

      function main() returns Int {
        var child = Child { operations.value = 42; };
        var parent = Parent { operations.child = ref child; };
        var index = 0;

        while (index < 200) {
          var garbage = Child { operations.value = index; };
          set garbage = Child { operations.value = index + 1; };
          set index = index + 1;
        }

        return parent.operations.child.operations.value;
      }
    """, "managed_gc_root_stress")

    check output == "42"

  test "protects managed call temporaries across nested safepoints":
    let output = runFeatureSource("""
      class Box {
        behavior operations {
          Int value;
        }
      }

      function make(Int value) returns Box {
        var resultBox = Box { operations.value = value; };
        var index = 0;

        while (index < 200) {
          var garbage = Box { operations.value = index; };
          set garbage = Box { operations.value = index + 1; };
          set index = index + 1;
        }

        return resultBox;
      }

      function sum(Box left, Box right) returns Int {
        return left.operations.value + right.operations.value;
      }

      function main() returns Int {
        return sum(make(11), make(31));
      }
    """, "managed_gc_temporary_arguments")

    check output == "42"

  test "constructed zero-field classes still use managed GC":
    let output = runFeatureSource("""
      class Token {}

      function main() returns Int {
        var token = Token {};
        var index = 0;

        while (index < 100) {
          var garbage = Token {};
          set garbage = Token {};
          set index = index + 1;
        }

        return 7;
      }
    """, "managed_gc_zero_field")

    check output == "7"


  test "deep live graph survives repeated collections and region reuse":
    let output = runFeatureSource("""
      class Node { behavior operations { Node? next; Int value; } }
      function main() returns Int {
        var head = Node { operations.next = none; operations.value = 0; };
        var i = 1;
        while (i < 10000) {
          set head = Node { operations.next = ref head; operations.value = i; };
          set i = i + 1;
        }
        set i = 0;
        while (i < 5000) {
          var garbage = Node { operations.next = none; operations.value = i; };
          set i = i + 1;
        }
        var node = ref head.operations.next;
        var count = 1;
        var present = true;
        while (present) {
          set present = false;
          if node exists {
            set present = true;
            set count = count + 1;
            set node = ref node.operations.next;
          }
        }
        return count;
      }
    """, "managed_gc_deep_graph")
    check output == "10000"

  test "reference-only descriptors preserve sparse class and interface edges after metadata growth":
    var source = """
      interface Readable { function value() returns Int; }
      class Leaf implements Readable {
        behavior data {
          Int number;
          function value() returns Int { return self.data.number; }
        }
      }
      class Mixed {
        behavior data {
          Int a;
          Leaf? first;
          Int b;
          Readable second;
          Int c;
          Leaf last;
          Int d;
        }
      }
      function build() returns Mixed {
        var item = Leaf { data.number = 20; };
        return Mixed {
          data.a = 1;
          data.first = Leaf { data.number = 10; };
          data.b = 2;
          data.second = item;
          data.c = 3;
          data.last = Leaf { data.number = 12; };
          data.d = 4;
        };
      }
      """
    # Ensure registration grows both type and field tables.
    for i in 0..<20:
      source.add "class Extra" & $i &
        " { behavior data { Int a; Int b; Int c; } }\n"
    source.add """
      function main() returns Int {
        var retained = build();
        var i = 0;
        while (i < 3000) {
          var garbage = Leaf { data.number = i; };
          set i = i + 1;
        }
        if retained.data.first exists {
          return retained.data.first.data.number +
            retained.data.second.value() + retained.data.last.data.number;
        }
        return -1;
      }
    """
    check runFeatureSource(source, "gc_reference_descriptors") == "42"
