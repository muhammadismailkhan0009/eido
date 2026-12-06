import std/[unittest, sets, tables, sequtils]
import support/compiler_test_support
import hir/program
import semantic/effects/behavior_effects

## Finds a resolved method key for the effect-analysis fixture.
proc methodFor(p: HirProgram, owner, member: string): CallableKey =
  let cls = p.classes.filterIt(it.sourceName == owner)[0]
  methodKey(cls.methods.filterIt(it.sourceName == member)[0].methodId)

## Finds a resolved function key for the effect-analysis fixture.
proc functionFor(p: HirProgram, name: string): CallableKey =
  functionKey(p.functions.filterIt(it.sourceName == name)[0].functionId)

suite "Behavior effect analysis":
  test "distinguishes local operations from transitive field effects across behaviors":
    let p = analyzeSource("""
      class Counter {
        behavior data {
          Int count;
          function increment() {
            set self.data.count = self.data.count + 1;
          }
        }
        behavior reports uses data {
          function read() returns Int { return self.data.count; }
          function update() { self.data.increment(); }
          function localOnly(Int x) returns Int {
            var a = x + 0;
            set a = a + 1;
            return a;
          }
        }
      }
      function run(Counter c) { c.reports.update(); }
      function main() {}
    """)
    let effects = inferBehaviorEffects(p)
    let count = ("Counter", "data", "count", false)
    let update = methodFor(p, "Counter", "update")
    let read = methodFor(p, "Counter", "read")
    let localOnly = methodFor(p, "Counter", "localOnly")
    check effects.facts[update].direct.writes.len == 0
    check count in effects.transitive[update].writes
    check count in effects.transitive[update].reads
    check count in effects.transitive[functionFor(p, "run")].writes
    check count in effects.transitive[read].reads
    check effects.transitive[read].writes.len == 0
    check effects.transitive[localOnly].writes.len == 0
    check effects.transitive[localOnly].reads.len == 0
    check effects.transitive[update].unknown == {}

  test "handles recursive calls, static fields and distinct function/method identity domains":
    let p = analyzeSource("""
      class State {
        behavior shared {
          Int State.counter = 0;
          function update() {
            set State.shared.counter = State.shared.counter + 1;
          }
        }
      }
      function a(Int n) { if (n > 0) { b(n - 1); } }
      function b(Int n) {
        State.shared.update();
        if (n > 0) { a(n - 1); }
      }
      function main() { a(3); }
    """)
    let effects = inferBehaviorEffects(p)
    let field = ("State", "shared", "counter", true)
    for name in ["a", "b", "main"]:
      let e = effects.transitive[functionFor(p, name)]
      check field in e.reads
      check field in e.writes
      check e.unknown == {}

  test "includes inherited contracts and implicit class invariant reads":
    let p = analyzeSource("""
      interface Account {
        function available() returns Int;
        function debit(Int amount) {
          require { amount <= self.available(); }
        }
      }
      class Bank implements Account {
        behavior funds {
          Int balance;
          function available() returns Int { return self.funds.balance; }
        }
        behavior limits { Int minimum; }
        behavior debitOps uses funds {
          function debit(Int amount) {
            set self.funds.balance = amount;
          }
        }
        invariant { self.funds.balance >= self.limits.minimum; }
      }
      function main() {}
    """)
    let effects = inferBehaviorEffects(p)
    let debit = effects.transitive[methodFor(p, "Bank", "debit")]
    check ("Bank", "funds", "balance", false) in debit.reads
    check ("Bank", "limits", "minimum", false) in debit.reads
    check ("Bank", "funds", "balance", false) in debit.writes
    check debit.unknown == {}

  test "records construction and identity-typed stores separately from existing writes":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      class Holder {
        behavior state {
          Item current;
          function replace(Item item) { set self.state.current = ref item; }
        }
      }
      function make() returns Holder {
        return Holder { state.current = Item { data.value = 1; }; };
      }
      function clone(Item item) returns Item {
        var duplicate = copy item;
        return duplicate;
      }
      function main() {}
    """)
    let effects = inferBehaviorEffects(p)
    let field = ("Holder", "state", "current", false)
    let construct = effects.transitive[functionFor(p, "make")]
    let replace = effects.transitive[methodFor(p, "Holder", "replace")]
    let clone = effects.transitive[functionFor(p, "clone")]
    check "Holder" in construct.constructions
    check "Item" in construct.constructions
    check field in construct.initializes
    check field in construct.identityStores
    check construct.writes.len == 0
    check field in replace.writes
    check field in replace.identityStores
    check "Item" in clone.copies
    check ueDeepCopy in clone.unknown

  test "propagates known interface targets but remains conservative about native and dynamic effects":
    let p = analyzeSource("""
      interface Operation { function run(); }
      native function external();
      class Worker implements Operation {
        behavior work {
          Int n;
          function run() { set self.work.n = 1; external(); }
        }
      }
      function invoke(Operation op) { op.run(); }
      function main() {}
    """)
    let effects = inferBehaviorEffects(p)
    let invoke = effects.transitive[functionFor(p, "invoke")]
    check ("Worker", "work", "n", false) in invoke.writes
    check ueNative in invoke.unknown
    check ueInterfaceDispatch in invoke.unknown

  test "preserves field ownership after generic specialization and chained access":
    let p = analyzeSource("""
      class Box<T> { behavior data { T value; } }
      class Holder {
        behavior state {
          Box<Int> box;
          function get() returns Int { return self.state.box.data.value; }
        }
      }
      function main() {}
    """)
    let effects = inferBehaviorEffects(p)
    let e = effects.transitive[methodFor(p, "Holder", "get")]
    check ("Holder", "state", "box", false) in e.reads
    check ("Box<Int>", "data", "value", false) in e.reads
    check e.unknown == {}
