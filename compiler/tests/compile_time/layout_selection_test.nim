import std/[os, osproc, strutils, unittest]
import pipeline/options
import pipeline/project_compiler
import support/project_fixture_support
import backend/nim/toolchain/compiler as nimCompiler
import compile_time/memory_metadata_phase
import tooling/compiler_service
import support/compiler_test_support
import support/feature_test_support

suite "Compile-time layout policy selection":
  test "direct selection activates named offsets and size in canonical metadata":
    let source = """
      class Data { behavior operations { Int first; Byte flag; Int last; } }
      layout Reversed for Data {
        var shape = Layout.operations.create();
        shape.operations.field("last");
        shape.operations.field("first");
        shape.operations.field("flag");
        shape.operations.align(32);
        return shape;
      }
      LayoutPolicy.select("Data", "Reversed");
      function main() returns Int {
        var item = Data { operations.first = 21; operations.flag = 1; operations.last = 7; };
        return item.operations.first + item.operations.last;
      }
    """
    let metadata = runMemoryMetadataPhase(analyzeSource(source))
    check metadata.activeLayouts.len == 1
    check metadata.activeLayouts[0].layoutName == "Reversed"
    check metadata.types[0].size == 32
    check metadata.types[0].alignment == 32
    check metadata.types[0].fields[0].fieldName == "last"
    check metadata.types[0].fields[0].offset == 0
    check metadata.types[0].fields[1].fieldName == "first"
    check metadata.types[0].fields[1].offset == 8
    check metadata.types[0].fields[2].offset == 16
    let output = compileProjectToNim(fixtureProject(source))
    check "bytes {.align: 32.}: array[32, byte]" in output
    check "cast[ptr int64](cast[uint](source) + uint(8))[]" in output

  test "selection changes physical inline Storage stride, alignment and field access":
    let source = """
      class Data { behavior operations { Byte flag; Int number; } }
      layout Wide for Data {
        var shape = Layout.operations.create();
        shape.operations.field("number");
        shape.operations.fieldAt("flag", 64);
        shape.operations.align(64);
        return shape;
      }
      LayoutPolicy.select("Data", "Wide");
      function main() returns Int {
        var storage = Storage<Data>.memory.allocate(2);
        var address = Storage<Data>.memory.address(storage);
        var stride = Storage<Data>.memory.size();
        var alignment = Storage<Data>.memory.alignment();
        Storage<Data>.memory.write(storage, 0, Data { operations.flag = 3; operations.number = 11; });
        Storage<Data>.memory.write(storage, 1, Data { operations.flag = 4; operations.number = 12; });
        var sum = Storage<Data>.memory.read(storage, 0).operations.number +
                  Storage<Data>.memory.read(storage, 1).operations.number;
        Storage<Data>.memory.release(storage);
        if (stride == 128 and alignment == 64 and
            address - (address / 64) * 64 == 0) {
          return sum;
        }
        return 0;
      }
    """
    check runNativeFeatureSource(source, "layout_storage_wide") == "23"

  test "selected layouts retain GC tracing despite relocated identity fields":
    let source = """
      class Child { behavior operations { Int value; } }
      class Parent { behavior operations { Child child; Int number; } }
      layout Reversed for Parent {
        var shape = Layout.operations.create();
        shape.operations.field("number");
        shape.operations.field("child");
        return shape;
      }
      LayoutPolicy.select("Parent", "Reversed");
      function main() returns Int {
        var child = Child { operations.value = 91; };
        var parent = Parent { operations.child = ref child; operations.number = 3; };
        var n = 0;
        while (n < 150) {
          var garbage = Child { operations.value = n; };
          set n = n + 1;
        }
        return parent.operations.child.operations.value + parent.operations.number;
      }
    """
    check runNativeFeatureSource(source, "layout_gc_tracing") == "94"

  test "rejects conflicting selections at equal specificity":
    let source = """
      class Data { behavior operations { Int first; Int last; } }
      layout A for Data {
        var shape = Layout.operations.create();
        shape.operations.field("first");
        shape.operations.field("last");
        return shape;
      }
      layout B for Data {
        var shape = Layout.operations.create();
        shape.operations.field("last");
        shape.operations.field("first");
        return shape;
      }
      LayoutPolicy.select("Data", "A");
      LayoutPolicy.select("Data", "B");
      function main() {}
    """
    expect ValueError:
      discard runMemoryMetadataPhase(analyzeSource(source))

  test "rejects unknown class and layout names":
    let source = """
      class Data { behavior operations { Int value; } }
      layout A for Data {
        var shape = Layout.operations.create();
        shape.operations.field("value");
        return shape;
      }
      LayoutPolicy.select("Data", "Absent");
      function main() {}
    """
    expect ValueError:
      discard runMemoryMetadataPhase(analyzeSource(source))

  test "user-defined class can group compile-time selections":
    let source = """
      class Data { behavior operations { Int value; Byte flag; } }
      layout Reverse for Data {
        var shape = Layout.operations.create();
        shape.operations.field("flag");
        shape.operations.field("value");
        return shape;
      }
      class Configuration {
        behavior operations {
          function useReversed() {
            LayoutPolicy.select("Data", "Reverse");
          }
        }
      }
      Configuration.operations.useReversed();
      function main() returns Int {
        var data = Data { operations.value = 37; operations.flag = 2; };
        return data.operations.value;
      }
    """
    let metadata = runMemoryMetadataPhase(analyzeSource(source))
    check metadata.activeLayouts.len == 1
    check metadata.types[0].fields[0].fieldName == "flag"
    check runNativeFeatureSource(source, "layout_user_config") == "37"

  test "template selection applies to every instantiated specialization":
    let source = """
      class Pair<T> { behavior operations { T value; Byte flag; } }
      layout Reverse<U> for Pair<U> {
        var shape = Layout.operations.create();
        shape.operations.field("flag");
        shape.operations.field("value");
        return shape;
      }
      LayoutPolicy.select("Pair", "Reverse");
      function main() returns Int {
        var one = Pair<Int> { operations.value = 4; operations.flag = 1; };
        var two = Pair<Byte> { operations.value = 7; operations.flag = 2; };
        return one.operations.value;
      }
    """
    let metadata = runMemoryMetadataPhase(analyzeSource(source))
    check metadata.activeLayouts.len == 2
    check runNativeFeatureSource(source, "layout_generic_selection") == "4"


  test "concrete generic selection overrides template-level selection":
    let source = """
      class Box<T> { behavior operations { Byte status; T value; } }
      layout ValueFirst<U> for Box<U> {
        var shape = Layout.operations.create();
        shape.operations.field("value");
        shape.operations.field("status");
        return shape;
      }
      layout StatusFirst<U> for Box<U> {
        var shape = Layout.operations.create();
        shape.operations.field("status");
        shape.operations.field("value");
        return shape;
      }
      LayoutPolicy.select("Box", "StatusFirst");
      LayoutPolicy.select("Box<Int>", "ValueFirst");
      function main() returns Int {
        var integer = Box<Int> { operations.value = 42; operations.status = 1; };
        var octet = Box<Byte> { operations.value = 7; operations.status = 2; };
        if (integer.operations.value == 42 and octet.operations.status == 2) { return 1; }
        return 0;
      }
    """
    let metadata = runMemoryMetadataPhase(analyzeSource(source))
    check metadata.activeLayouts.len == 2
    for layout in metadata.activeLayouts:
      if layout.className == "Box<Int>":
        check layout.layoutName == "ValueFirst<Int>"
      if layout.className == "Box<Byte>":
        check layout.layoutName == "StatusFirst<Byte>"
    check runNativeFeatureSource(source, "layout_generic_override") == "1"

  test "GC traces moved child reference fields and honors object alignment":
    let source = """
      class Child { behavior operations { Int value; } }
      class Parent { behavior operations { Child child; Int number; } }
      layout Aligned for Parent {
        var shape = Layout.operations.create();
        shape.operations.field("number");
        shape.operations.field("child");
        shape.operations.align(64);
        return shape;
      }
      LayoutPolicy.select("Parent", "Aligned");
      function main() returns Int {
        var child = Child { operations.value = 89; };
        var parent = Parent { operations.child = ref child; operations.number = 5; };
        var i = 0;
        while (i < 100) {
          var temp = Child { operations.value = i; };
          set i = i + 1;
        }
        return parent.operations.child.operations.value + parent.operations.number;
      }
    """
    let outPath = getTempDir() / ("eido_selected_layout_gc_" & $getCurrentProcessId())
    defer:
      if fileExists(outPath): removeFile(outPath)
    let generated = compileProjectToNim(
      fixtureProject(source),
      CompilationOptions(memoryPolicy: DefaultMemoryPolicy)
    )
    check "_alignment = int64(64)" in generated
    nimCompiler.compileWithNim(generated, outPath)
    check execProcess(outPath).strip() == "94"

  test "ordinary construction and inline Storage use the same selected bytes":
    let source = """
      class Account { behavior operations { Int balance; Byte flag; } }
      layout NonDefault for Account {
        var shape = Layout.operations.create();
        shape.operations.field("flag");
        shape.operations.fieldAt("balance", 32);
        shape.operations.align(32);
        return shape;
      }
      LayoutPolicy.select("Account", "NonDefault");
      function main() returns Int {
        var original = Account { operations.balance = 24; operations.flag = 5; };
        var slots = Storage<Account>.memory.allocate(2);
        Storage<Account>.memory.write(slots, 0, copy original);
        Storage<Account>.memory.write(slots, 1, Account { operations.balance = 31; operations.flag = 6; });
        var resultValue = Storage<Account>.memory.read(slots, 0).operations.balance +
          Storage<Account>.memory.read(slots, 1).operations.balance + original.operations.balance;
        Storage<Account>.memory.release(slots);
        return resultValue;
      }
    """
    check runNativeFeatureSource(source, "layout_copy_inline") == "79"

  test "zero-field class selection still has physical stride and alignment":
    let source = """
      class Empty {}
      layout AlignedEmpty for Empty {
        var shape = Layout.operations.create();
        shape.operations.align(64);
        return shape;
      }
      LayoutPolicy.select("Empty", "AlignedEmpty");
      function main() returns Int {
        var slots = Storage<Empty>.memory.allocate(2);
        var bytes = Storage<Empty>.memory.size();
        var alignment = Storage<Empty>.memory.alignment();
        var address = Storage<Empty>.memory.address(slots);
        Storage<Empty>.memory.write(slots, 0, Empty {});
        var object = Empty {};
        Storage<Empty>.memory.release(slots);
        if (bytes == 64 and alignment == 64 and
            address - (address / 64) * 64 == 0) { return 1; }
        return 0;
      }
    """
    check runNativeFeatureSource(source, "layout_zero_field") == "1"
