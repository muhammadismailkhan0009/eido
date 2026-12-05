import std/[strutils, unittest]
import support/feature_test_support

import support/feature_batch_support

suite "Storage explicit placement":
  test "successful native Storage scenarios (batched)":
    let results = runNativeFeatureBatch(@[
      NativeFeatureCase(
        name: "reserveAt places typed data within native backing without another allocation",
        source: """
      function main() returns Int {
        var backing = Storage<Byte>.memory.allocateRaw(1, 128);
        var address = Alignment.alignmentOps.alignUp(Storage<Byte>.memory.address(backing), 8);
        var placed = Storage<Int>.memory.reserveAt(backing, address, 3);
        Storage<Int>.memory.write(placed, 2, 73);
        var seen = Storage<Int>.memory.read(placed, 2);
        Storage<Int>.memory.release(placed);
        var view = Storage<Int>.memory.viewAt(
            backing, address - Storage<Byte>.memory.address(backing) + 16
        );
        var afterRelease = Storage<Int>.memory.read(view, 0);
        Storage<Byte>.memory.release(backing);
        return seen + afterRelease;
      }
    """,
        expected: "146"
      ),
      NativeFeatureCase(
        name: "release of a placed region does not free backing",
        source: """
      function main() returns Int {
        var backing = Storage<Byte>.memory.allocateRaw(1, 64);
        var at = Alignment.alignmentOps.alignUp(Storage<Byte>.memory.address(backing), 8);
        var placed = Storage<Int>.memory.reserveAt(backing, at, 1);
        Storage<Int>.memory.write(placed, 0, 33);
        Storage<Int>.memory.release(placed);
        var again = Storage<Int>.memory.reserveAt(backing, at, 1);
        var value = Storage<Int>.memory.read(again, 0);
        Storage<Int>.memory.release(again);
        Storage<Byte>.memory.release(backing);
        return value;
      }
    """,
        expected: "33"
      ),
      NativeFeatureCase(
        name: "borrowed SRAM-style regions support explicit placement without native allocation",
        source: """
      function main() returns Int {
        // Simulate the hardware-provided SRAM address using valid host memory.
        var ownedByPlatform = Storage<Byte>.memory.allocateRaw(1, 128);
        var address = Storage<Byte>.memory.address(ownedByPlatform);
        var sram = Storage<Byte>.memory.borrowAddress(address, 1, 128);
        var placement = Alignment.alignmentOps.alignUp(address, Storage<Int>.memory.alignment());
        var users = Storage<Int>.memory.reserveAt(sram, placement, 2);
        Storage<Int>.memory.write(users, 1, 87);
        var resultValue = Storage<Int>.memory.read(users, 1);
        Storage<Int>.memory.release(users);
        Storage<Byte>.memory.release(ownedByPlatform);
        return resultValue;
      }
    """,
        expected: "87"
      ),
      NativeFeatureCase(
        name: "Alignment performs pure arithmetic",
        source: """
      function main() returns Int {
        var next = Alignment.alignmentOps.alignUp(19, 16);
        var padding = Alignment.alignmentOps.padding(19, 16);
        if (not Alignment.alignmentOps.isAligned(next, 16)) { return 0; }
        return next + padding + Alignment.alignmentOps.alignDown(31, 16);
      }
    """,
        expected: "61"
      ),
      NativeFeatureCase(
        name: "Alignment observes address limits without overflowing",
        source: """
      function main() returns Int {
        var maximum = 9223372036854775807;
        if (Alignment.alignmentOps.alignUp(maximum, 1) != maximum) { return 0; }
        if (Alignment.alignmentOps.alignUp(maximum - 7, 8) != maximum - 7) { return 0; }
        if (Alignment.alignmentOps.isAligned(maximum, 8)) { return 0; }
        return Alignment.alignmentOps.padding(maximum, 8);
      }
    """,
        expected: "1"
      ),
      NativeFeatureCase(
        name: "empty typed and raw allocations have no backing and can be released",
        source: """
      function main() returns Int {
        var typed = Storage<Int>.memory.allocate(0);
        var raw = Storage<Byte>.memory.allocateRaw(0, 8);
        var sum = Storage<Int>.memory.capacity(typed) + Storage<Int>.memory.address(typed)
            + Storage<Byte>.memory.capacity(raw) + Storage<Byte>.memory.address(raw);
        Storage<Int>.memory.release(typed);
        Storage<Byte>.memory.release(raw);
        set typed = Storage<Int>.memory.allocate(2);
        Storage<Int>.memory.write(typed, 1, 42);
        var value = Storage<Int>.memory.read(typed, 1);
        Storage<Int>.memory.release(typed);
        return sum + value;
      }
    """,
        expected: "42"
      )
    ], "reserve_at_variants_test")
    for item in results:
      checkpoint(item.name)
      check item.actual == item.expected

  test "reserveAt rejects memory outside backing region":
    let source = """
      function main() {
        var backing = Storage<Byte>.memory.allocateRaw(1, 24);
        var placed = Storage<Int>.memory.reserveAt(
            backing, Storage<Byte>.memory.address(backing), 4
        );
      }
    """
    let execution = runFailingNativeFeatureSource(source, "storage_reserve_outside")
    check execution.exitCode != 0
    check "outside backing region" in execution.output

  test "reserveAt rejects a misaligned address":
    let source = """
      function main() {
        var backing = Storage<Byte>.memory.allocateRaw(1, 64);
        var badAddress = Storage<Byte>.memory.address(backing) + 1;
        var placed = Storage<Int>.memory.reserveAt(backing, badAddress, 1);
      }
    """
    let execution = runFailingNativeFeatureSource(source, "storage_reserve_misaligned")
    check execution.exitCode != 0
    check "require contract failed" in execution.output


  test "borrowAddress rejects a nonempty null native region":
    let source = """
      function main() returns Int {
        var raw = Storage<Byte>.memory.borrowAddress(0, 1, 8);
        return Storage<Byte>.memory.capacity(raw);
      }
    """
    let execution = runFailingNativeFeatureSource(source, "storage_borrow_null")
    check execution.exitCode != 0
    check "nonempty native Storage cannot use a nil address" in execution.output
