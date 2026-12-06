import std/[unittest, strutils, sequtils]
import support/compiler_test_support
import support/feature_test_support

suite "Byte Storage range equality":
  test "contiguous ranges respect offsets, byte values, length and overlap":
    check runFeatureSource("""
      function main() returns Bool {
        var a = Storage<Byte>.memory.allocate(6);
        var b = Storage<Byte>.memory.allocate(4);
        Storage<Byte>.memory.write(a, 1, 127);
        Storage<Byte>.memory.write(a, 2, 42);
        Storage<Byte>.memory.write(a, 3, 126);
        Storage<Byte>.memory.write(b, 0, 127);
        Storage<Byte>.memory.write(b, 1, 42);
        Storage<Byte>.memory.write(b, 2, 126);
        var equal = Storage<Byte>.memory.equalRange(a, 1, b, 0, 3);
        var unequal = Storage<Byte>.memory.equalRange(a, 0, b, 0, 3);
        var empty = Storage<Byte>.memory.equalRange(a, 6, b, 4, 0);
        var alias = Storage<Byte>.memory.equalRange(a, 1, a, 1, 3);
        Storage<Byte>.memory.release(a);
        Storage<Byte>.memory.release(b);
        return equal and not unequal and empty and alias;
      }
    """, "storage_equal_contiguous") == "true"

  test "strided slots compare only logical byte values":
    check runFeatureSource("""
      function main() returns Bool {
        var a = Storage<Byte>.memory.allocateRaw(3, 16);
        var b = Storage<Byte>.memory.allocate(3);
        Storage<Byte>.memory.write(a, 0, 1);
        Storage<Byte>.memory.write(a, 1, 125);
        Storage<Byte>.memory.write(a, 2, 3);
        Storage<Byte>.memory.write(b, 0, 1);
        Storage<Byte>.memory.write(b, 1, 125);
        Storage<Byte>.memory.write(b, 2, 3);
        var same = Storage<Byte>.memory.equalRange(a, 0, b, 0, 3);
        Storage<Byte>.memory.write(b, 1, 2);
        var different = not Storage<Byte>.memory.equalRange(a, 0, b, 0, 3);
        Storage<Byte>.memory.release(a);
        Storage<Byte>.memory.release(b);
        return same and different;
      }
    """, "storage_equal_strided") == "true"

  test "packed byte views use logical slot equality":
    check runFeatureSource("""
      function main() returns Bool {
        var a = Storage<Byte>.memory.allocatePacked(3);
        var b = Storage<Byte>.memory.allocate(3);
        Storage<Byte>.memory.write(a, 0, 7);
        Storage<Byte>.memory.write(a, 1, 21);
        Storage<Byte>.memory.write(a, 2, 42);
        Storage<Byte>.memory.write(b, 0, 7);
        Storage<Byte>.memory.write(b, 1, 21);
        Storage<Byte>.memory.write(b, 2, 42);
        var same = Storage<Byte>.memory.equalRange(a, 0, b, 0, 3);
        Storage<Byte>.memory.release(a);
        Storage<Byte>.memory.release(b);
        return same;
      }
    """, "storage_equal_packed") == "true"

  test "out-of-range comparison traps before accessing memory":
    let execution = runFailingNativeFeatureSource("""
      function main() returns Bool {
        var a = Storage<Byte>.memory.allocate(2);
        return Storage<Byte>.memory.equalRange(a, 1, a, 0, 2);
      }
    """, "storage_equal_bounds")
    check execution.exitCode != 0
    check "require contract failed in method 'equalRange'" in execution.output

  test "equality is ordinary Eido HIR, not a native method":
    let p = analyzeSource("""
      function main() returns Bool {
        var a = Storage<Byte>.memory.allocate(1);
        var same = Storage<Byte>.memory.equalRange(a, 0, a, 0, 1);
        Storage<Byte>.memory.release(a);
        return same;
      }
    """)
    let raw = p.classes.filterIt(it.sourceName.endsWith("Storage<Byte>"))[0]
    let equal = raw.methods.filterIt(it.sourceName == "equalRange")[0]
    check not equal.isNative
    check equal.body.len > 0
    check equal.behaviorName == "memory"

  test "unaligned packed views compare logical bytes, not gap bits":
    check runFeatureSource("""
      function main() returns Bool {
        var backing = Storage<Byte>.memory.allocateBits(64);
        Storage<Byte>.memory.fillBits(backing, 0, 64, true);
        var packed = Storage<Byte>.memory.viewBits(backing, 3, 4, 13);
        var ordinary = Storage<Byte>.memory.allocate(4);
        var i = 0;
        while (i < 4) {
          Storage<Byte>.memory.write(packed, i, 42);
          Storage<Byte>.memory.write(ordinary, i, 42);
          set i = i + 1;
        }
        var same = Storage<Byte>.memory.equalRange(packed, 0, ordinary, 0, 4);
        Storage<Byte>.memory.write(ordinary, 3, 41);
        var different = not Storage<Byte>.memory.equalRange(packed, 0, ordinary, 0, 4);
        Storage<Byte>.memory.release(backing);
        Storage<Byte>.memory.release(ordinary);
        return same and different;
      }
    """, "storage_equal_unaligned_packed") == "true"

  test "whole-range validation precedes a potential early mismatch":
    let execution = runFailingNativeFeatureSource("""
      function main() returns Bool {
        var a = Storage<Byte>.memory.allocate(2);
        var b = Storage<Byte>.memory.allocate(1);
        Storage<Byte>.memory.write(a, 0, 42);
        return Storage<Byte>.memory.equalRange(a, 0, b, 0, 2);
      }
    """, "storage_equal_full_validation")
    check execution.exitCode != 0
    check "require contract failed in method 'equalRange'" in execution.output
