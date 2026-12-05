import std/[os, osproc, strutils, unittest]
import support/project_fixture_support
import pipeline/[options, project_compiler]
import backend/nim/toolchain/compiler as nimCompiler

import support/feature_batch_support

suite "Storage<Class> inline payloads":
  test "successful native Storage scenarios (batched)":
    let results = runNativeFeatureBatch(@[
      NativeFeatureCase(
        name: "inline class payloads survive GC pressure independently of managed objects",
        source: """
      class Account {
        behavior operations {
          Int balance;
        }
      }

      function fill(Storage<Account> slots) {
        Storage<Account>.memory.write(slots, 0, Account { operations.balance = 42; });
        Storage<Account>.memory.write(slots, 1, Account { operations.balance = 11; });
      }

      function main() returns Int {
        var slots = Storage<Account>.memory.allocate(2);
        fill(slots);
        var n = 0;
        while (n < 140) {
          var temporary = Account { operations.balance = n; };
          set n = n + 1;
        }
        var first = ref Storage<Account>.memory.read(slots, 0);
        var second = ref Storage<Account>.memory.read(slots, 1);
        var value = first.operations.balance + second.operations.balance;
        Storage<Account>.memory.release(slots);
        return value;
      }
    """,
        expected: "53"
      ),
      NativeFeatureCase(
        name: "class Storage slices borrow the owner but retain access to elements",
        source: """
      class Account { behavior operations { Int balance; } }

      function main() returns Int {
        var slots = Storage<Account>.memory.allocate(3);
        Storage<Account>.memory.write(slots, 2, Account { operations.balance = 39; });
        var tail = Storage<Account>.memory.slice(slots, 2, 1);
        var item = ref Storage<Account>.memory.read(tail, 0);
        var resultValue = item.operations.balance;
        Storage<Account>.memory.release(slots);
        return resultValue;
      }
    """,
        expected: "39"
      ),
      NativeFeatureCase(
        name: "inline Storage frees its entire owned backing",
        source: """
      class Account { behavior operations { Int balance; } }

      function main() returns Int {
        var slots = Storage<Account>.memory.allocate(1);
        Storage<Account>.memory.write(slots, 0, Account { operations.balance = 12; });
        Storage<Account>.memory.release(slots);
        var temporary = Account { operations.balance = 7; };
        return temporary.operations.balance;
      }
    """,
        expected: "7"
      ),
      NativeFeatureCase(
        name: "generic class payloads are stored directly",
        source: """
      class Box<T> {
        behavior operations {
          T value;
        }
      }

      function main() returns Int {
        var slots = Storage<Box<Int>>.memory.allocate(1);
        Storage<Box<Int>>.memory.write(slots, 0, Box<Int> { operations.value = 29; });
        var box = ref Storage<Box<Int>>.memory.read(slots, 0);
        var resultValue = box.operations.value;
        Storage<Box<Int>>.memory.release(slots);
        return resultValue;
      }
    """,
        expected: "29"
      ),
      NativeFeatureCase(
        name: "inline class slots use payload size rather than reference size",
        source: """
      class Account {
        behavior operations {
          Int balance;
          Int number;
        }
      }
      function main() returns Int {
        var slots = Storage<Account>.memory.allocate(2);
        var correctSize = Storage<Account>.memory.size() == Storage<Int>.memory.size() * 2;
        var endView = Storage<Account>.memory.slice(slots, 1, 1);
        var contiguous = (
          Storage<Account>.memory.address(endView) -
          Storage<Account>.memory.address(slots)
        ) == Storage<Account>.memory.size();
        Storage<Account>.memory.release(slots);
        if (correctSize and contiguous) { return 1; }
        return 0;
      }
    """,
        expected: "1"
      ),
      NativeFeatureCase(
        name: "ref to inline class mutates the underlying slot",
        source: """
      class Account {
        behavior operations {
          Int balance;
          function update(Int value) { set self.operations.balance = value; }
        }
      }
      function main() returns Int {
        var slots = Storage<Account>.memory.allocate(1);
        Storage<Account>.memory.write(slots, 0, Account { operations.balance = 12; });
        var alias = ref Storage<Account>.memory.read(slots, 0);
        alias.operations.update(34);
        var value = Storage<Account>.memory.read(slots, 0).operations.balance;
        Storage<Account>.memory.release(slots);
        return value;
      }
    """,
        expected: "34"
      ),
      NativeFeatureCase(
        name: "explicit copy writes independent inline payload",
        source: """
      class Account {
        behavior operations {
          Int balance;
          function update(Int value) { set self.operations.balance = value; }
        }
      }
      function main() returns Int {
        var original = Account { operations.balance = 21; };
        var slots = Storage<Account>.memory.allocate(1);
        Storage<Account>.memory.write(slots, 0, copy original);
        original.operations.update(88);
        var saved = Storage<Account>.memory.read(slots, 0).operations.balance;
        Storage<Account>.memory.release(slots);
        return saved + original.operations.balance;
      }
    """,
        expected: "109"
      ),
      NativeFeatureCase(
        name: "class-owned inline Storage is initialized before application class state",
        source: """
      class Account { behavior operations { Int balance; } }
      class Cache {
        behavior operations {
          Storage<Account> Cache.items = Storage<Account>.memory.allocate(1);
          function store() {
            Storage<Account>.memory.write(Cache.operations.items, 0, Account { operations.balance = 61; });
          }
          function read() returns Int {
            return Storage<Account>.memory.read(Cache.operations.items, 0).operations.balance;
          }
          function close() { Storage<Account>.memory.release(Cache.operations.items); }
        }
      }
      function main() returns Int {
        Cache.operations.store();
        var n = 0;
        while (n < 120) {
          var unused = Account { operations.balance = n; };
          set n = n + 1;
        }
        var value = Cache.operations.read();
        Cache.operations.close();
        return value;
      }
    """,
        expected: "61"
      ),
      NativeFeatureCase(
        name: "copying a class read from Storage creates a detached identity",
        source: """
      class Account {
        behavior operations {
          Int balance;
          function change(Int value) { set self.operations.balance = value; }
        }
      }

      function main() returns Int {
        var accounts = Storage<Account>.memory.allocate(1);
        Storage<Account>.memory.write(accounts, 0, Account { operations.balance = 23; });
        var detached = copy Storage<Account>.memory.read(accounts, 0);
        detached.operations.change(42);
        var originalBalance = Storage<Account>.memory.read(accounts, 0).operations.balance;
        Storage<Account>.memory.release(accounts);
        return originalBalance + detached.operations.balance;
      }
    """,
        expected: "65"
      ),
      NativeFeatureCase(
        name: "class Storage construction uses its own physical backing",
        source: """
      class Account { behavior operations { Int balance; } }
      function main() returns Int {
        var accounts = Storage<Account>.memory.allocate(1);
        Storage<Account>.memory.write(accounts, 0, Account { operations.balance = 42; });
        var value = Storage<Account>.memory.read(accounts, 0).operations.balance;
        Storage<Account>.memory.release(accounts);
        return value;
      }
    """,
        expected: "42"
      )
    ], "storage_class_test")
    for item in results:
      checkpoint(item.name)
      check item.actual == item.expected

  test "GC policy does not own manual inline Storage":
    let source = """
      class Account { behavior operations { Int balance; } }

      function fill(Storage<Account> slots) {
        Storage<Account>.memory.write(slots, 0, Account { operations.balance = 77; });
      }

      function main() returns Int {
        var slots = Storage<Account>.memory.allocate(1);
        fill(slots);
        var index = 0;
        while (index < 16) {
          var scratch = Account { operations.balance = index; };
          set index = index + 1;
        }
        var account = ref Storage<Account>.memory.read(slots, 0);
        var balance = account.operations.balance;
        Storage<Account>.memory.release(slots);
        return balance;
      }
    """
    let outputPath = getTempDir() /
      ("eido_storage_class_gc_" & $getCurrentProcessId())
    defer:
      if fileExists(outputPath):
        removeFile(outputPath)
    let generated = compileProjectToNim(
      fixtureProject(source),
      CompilationOptions(
        memoryPolicy: DefaultMemoryPolicy
      )
    )
    nimCompiler.compileWithNim(generated, outputPath)
    check execProcess(outputPath).strip() == "77"
