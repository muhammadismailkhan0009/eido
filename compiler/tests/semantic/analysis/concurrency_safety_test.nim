import std/[unittest, sequtils, os, strutils, sets]
import support/project_fixture_support
import tooling/compiler_service
import project/model
import project/modules/loader

## Checks a fixture and returns its advisory concurrency safety report.
proc report(source: string): ConcurrencySafetyReport =
  let root = getTempDir() / ("eido_flow_safety_" & $getCurrentProcessId())
  createDir(root)
  defer: removeDir(root)
  writeFile(root / "module.yaml", "module: safety_fixture\nsources: [.]\n" & (if "interface TestWriter" in source: "exports: [TestWriter]\n" else: ""))
  for unit in fixtureProject(source).sources:
    if not unit.embeddedSdk: writeFile(root / unit.path, unit.text)
  let checked = checkProject(loadModuleProject(root / "module.yaml", ptExecutable))
  if not checked.success:
    raise newException(ValueError, checked.diagnostics[0].message)
  analyzeConcurrencySafety(checked)

suite "Advisory structured flow safety":
  test "same nominal mutable field conflicts while distinct behaviors do not overlap":
    let r = report("""
      class Counter {
        behavior first {
          Int x;
          function increment() returns Int {
            set self.first.x = self.first.x + 1;
            return self.first.x;
          }
        }
        behavior second {
          Int y;
          function incrementOther() returns Int {
            set self.second.y = self.second.y + 1;
            return self.second.y;
          }
        }
      }
      function run(ExecutionRuntime runtime, Counter c) returns Int {
        flow(runtime) {
          var a = cpu c.first.increment();
          var b = cpu c.first.increment();
          var d = cpu c.second.incrementOther();
          return a + b + d;
        }
      }
      function main() {}
    """)
    check r.tasks.len == 3
    check r.comparedPairs == 3
    check r.conflicts.len == 1
    check r.conflicts[0].field.behaviorName == "first"
    check r.conflicts[0].field.member == "x"
    check r.diagnostics.anyIt(it.code == "EIDO5100")

  test "actual readiness edges exclude ordered tasks, including transitive edges":
    let r = report("""
      class State {
        behavior data {
          Int State.counter = 0;
          function add(Int n) returns Int {
            set State.data.counter = State.data.counter + n;
            return State.data.counter;
          }
        }
      }
      function run(ExecutionRuntime runtime) returns Int {
        flow(runtime) {
          var a = cpu State.data.add(1);
          var b = cpu State.data.add(a);
          var c = cpu State.data.add(b);
          return c;
        }
      }
      function main() {}
    """)
    check r.tasks.len == 3
    check r.orderedPairs == 3
    check r.conflicts.len == 0

  test "unknown dispatch is reported rather than silently marked independent":
    let r = report("""
      interface TestWriter { function write(Int n) returns Int; }
      function run(ExecutionRuntime runtime, TestWriter writer) returns Int {
        flow(runtime) {
          var a = cpu writer.write(1);
          var b = cpu writer.write(2);
          return a + b;
        }
      }
      function main() {}
    """)
    check r.tasks.len == 2
    check r.diagnostics.countIt(it.code == "EIDO5101") == 2
    for task in r.tasks: check ueInterfaceDispatch in task.effects.unknown

  test "a repeated task site can conflict with itself":
    let r = report("""
      class State {
        behavior shared {
          Int State.counter = 0;
          function add() { set State.shared.counter = State.shared.counter + 1; }
        }
      }
      function run(ExecutionRuntime runtime) {
        flow(runtime) {
          var i = 0;
          while (i < 3) {
            cpu State.shared.add();
            set i = i + 1;
          }
        }
      }
      function main() {}
    """)
    check r.tasks.len == 1
    check r.tasks[0].site.repeated
    check r.conflicts.len == 1
    check r.conflicts[0].first == r.conflicts[0].second

  test "transitive effects and nominal read/write overlap are preserved":
    let r = report("""
      class State {
        behavior shared {
          Int State.counter = 0;
          function add() returns Int {
            set State.shared.counter = State.shared.counter + 1;
            return State.shared.counter;
          }
          function read() returns Int { return State.shared.counter; }
        }
      }
      function nested() returns Int { return State.shared.add(); }
      function run(ExecutionRuntime runtime) returns Int {
        flow(runtime) {
          var a = cpu nested();
          var b = cpu State.shared.read();
          return a + b;
        }
      }
      function main() {}
    """)
    check r.conflicts.len == 1
    check r.conflicts[0].field.classOwned

  test "independent lexical scopes and non-flow code are not sibling pairs":
    let r = report("""
      function one(Int n) returns Int { return n + 1; }
      function run(ExecutionRuntime runtime) returns Int {
        var total = 0;
        flow(runtime) { var a = cpu one(1); set total = a; }
        flow(runtime) { var b = cpu one(2); set total = total + b; }
        return total;
      }
      function main() {}
    """)
    check r.tasks.len == 2
    check r.comparedPairs == 0
    check r.conflicts.len == 0

  test "replacing a deferred handle does not invent a readiness edge":
    let r = report("""
      class State {
        behavior shared {
          Int State.counter = 0;
          function add(Int n) returns Int {
            set State.shared.counter = State.shared.counter + n;
            return State.shared.counter;
          }
        }
      }
      function run(ExecutionRuntime runtime) returns Int {
        flow(runtime) {
          var a = cpu State.shared.add(1);
          set a = 2;
          var b = cpu State.shared.add(a);
          return b;
        }
      }
      function main() {}
    """)
    check r.tasks.len == 2
    check r.orderedPairs == 0
    check r.conflicts.len == 1

  test "Storage backing writes propagate through views, locals and static helpers":
    let r = report("""
      class Table {
        behavior data {
          Storage<Int> values;
          function write(Int n) {
            var view = Storage<Int>.memory.slice(self.data.values, 0, 1);
            storeValue(view, n);
          }
          function read() returns Int {
            return Storage<Int>.memory.read(self.data.values, 0);
          }
        }
      }
      function storeValue(Storage<Int> target, Int value) {
        Storage<Int>.memory.write(target, 0, value);
      }
      function run(ExecutionRuntime runtime, Table table) returns Int {
        flow(runtime) {
          cpu table.data.write(1);
          var b = cpu table.data.read();
          return b;
        }
      }
      function main() {}
    """)
    check r.tasks.len == 2
    check r.tasks[0].storageWrites.len == 1
    check r.tasks[1].storageReads.len == 1
    check r.conflicts.len == 1
    check r.conflicts[0].backingStorage
    check r.conflicts[0].field.member == "values"

  test "actual 1BRC partition tasks expose worker-table backing effects":
    let root = currentSourcePath().parentDir.parentDir.parentDir.parentDir.parentDir
    let checked = checkProject(loadModuleProject(root / "examples/one_billion_rows/module.yaml", ptExecutable))
    check checked.success
    if checked.success:
      let r = analyzeConcurrencySafety(checked)
      let tasks = r.tasks.filterIt(it.site.targetName.endsWith(".scan"))
      check tasks.len == 4
      for task in tasks:
        check task.storageWrites.toSeq.anyIt(it.owner.endsWith(".Stations") and it.member == "stats")
      check r.conflicts.anyIt(it.backingStorage and it.field.owner.endsWith(".Stations"))
