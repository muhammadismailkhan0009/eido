import std/[unittest, sets, tables, sequtils, os, strutils]
import project/model
import project/modules/loader
import tooling/compiler_service
import support/compiler_test_support
import hir/[program, declarations, statements]
import semantic/lifetime/lifetime_analysis
import semantic/effects/suspension/inference
import semantic/symbols/ids

## Looks up a named checked function in a test program.
proc fn(p: HirProgram, name: string): HirFunction =
  p.functions.filterIt(it.sourceName == name)[0]
## Obtains the callable key for a named test function.
proc key(p: HirProgram, name: string): CallableKey =
  functionKey(p.fn(name).functionId)
## Obtains the callable key for a named method on a test owner.
proc methodKeyFor(p: HirProgram, owner, member: string): CallableKey =
  methodKey(p.classes.filterIt(it.sourceName == owner)[0].methods.filterIt(it.sourceName == member)[0].methodId)

suite "Nominal lifetime analysis":
  test "read-only calls do not retain local identities, static publication does":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      class Registry {
        behavior state {
          Item? Registry.item = none;
          function save(Item item) { set Registry.state.item = ref item; }
        }
      }
      function inspect(Item item) returns Int { return item.data.value; }
      function publish(Item item) { Registry.state.save(item); }
      function main() returns Int {
        var local = Item { data.value = 1; };
        var shared = Item { data.value = 2; };
        publish(shared);
        return inspect(local);
      }
    """)
    let a = inferLifetime(p)
    check a.escapes.callables[p.key("inspect")].inputs[0].reasons == {}
    check erStored in a.escapes.callables[p.key("publish")].inputs[0].reasons
    let sites = a.escapes.callables[p.key("main")].sites
    check sites.len == 2
    check sites[0].reasons == {}
    check sites[1].reasons == {erStored}
    check ("Registry", "state", "item", true) in sites[1].storedInto

  test "ref propagates identity whereas detached copy has its own site":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      class Holder { behavior data { Item item; } }
      function wrap(Item item) returns Holder {
        return Holder { data.item = ref item; };
      }
      function clone(Item item) returns Item {
        var other = copy item;
        return other;
      }
      function main() returns Holder {
        var original = Item { data.value = 1; };
        var alias = ref original;
        return wrap(alias);
      }
    """)
    let a = inferEscapes(p)
    check a.callables[p.key("wrap")].inputs[0].reasons == {erReturned}
    check a.callables[p.key("clone")].inputs[0].reasons == {}
    check a.callables[p.key("clone")].sites[0].kind == iskCopy
    check a.callables[p.key("clone")].sites[0].reasons == {erReturned}
    check a.callables[p.key("main")].sites[0].reasons == {erReturned}

  test "publication propagates through recursive calls and field projection":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      class Holder { behavior data { Item item; } }
      interface Sink { function accept(Item item); }
      native function opaqueMarker(Int value);
      function first(Holder holder, Sink sink, Int n) {
        if (n > 0) { second(holder, sink, n - 1); }
      }
      function second(Holder holder, Sink sink, Int n) {
        sink.accept(holder.data.item);
        opaqueMarker(n);
        if (n > 0) { first(holder, sink, n - 1); }
      }
      function demo(Sink sink) {
        var item = Item { data.value = 1; };
        var holder = Holder { data.item = ref item; };
        first(holder, sink, 3);
      }
      function main() {}
    """)
    let a = inferEscapes(p)
    for name in ["first", "second"]:
      check erOpaqueCall in a.callables[p.key(name)].inputs[0].reasons
      check not a.callables[p.key(name)].inputs[2].tracked
    for site in a.callables[p.key("demo")].sites:
      check erOpaqueCall in site.reasons
    check euNative in a.callables[p.key("demo")].uncertainty
    check euDynamicDispatch in a.callables[p.key("demo")].uncertainty

  test "field replacement and dynamic calls remain conservative":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      interface Consumer { function consume(Item item); }
      class Holder {
        behavior state {
          Item item;
          function replace(Item incoming) { set self.state.item = ref incoming; }
        }
      }
      function act(Holder holder, Consumer consumer) {
        var one = Item { data.value = 1; };
        var two = Item { data.value = 2; };
        holder.state.replace(one);
        consumer.consume(two);
      }
      function main() {}
    """)
    let a = inferEscapes(p)
    check erStored in a.callables[p.methodKeyFor("Holder", "replace")].inputs[1].reasons
    let act = a.callables[p.key("act")]
    check act.sites[0].reasons == {erStored}
    check ("Holder", "state", "item", false) in act.sites[0].storedInto
    check act.sites[1].reasons == {erOpaqueCall}
    check euDynamicDispatch in act.uncertainty

  test "copying graphs with interface handles preserves possible nested sharing":
    let p = analyzeSource("""
      interface Value { function read() returns Int; }
      class Item implements Value {
        behavior data {
          Int value;
          function read() returns Int { return self.data.value; }
        }
      }
      class Holder { behavior data { Value item; } }
      function clone(Holder holder) returns Holder {
        var other = copy holder;
        return other;
      }
      function main() {}
    """)
    let a = inferEscapes(p).callables[p.key("clone")]
    check euSharedCopy in a.uncertainty
    check erReturned in a.inputs[0].reasons
    check a.sites[0].reasons == {erReturned}

  test "flow-insensitive origins include alternatives and loop-carried assignments":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      interface Sink { function accept(Item item); }
      function run(Sink sink, Bool condition) {
        var current = Item { data.value = 1; };
        var other = Item { data.value = 2; };
        while (condition) {
          sink.accept(current);
          set current = ref other;
          if (condition) { break; }
        }
      }
      function main() {}
    """)
    let a = inferEscapes(p).callables[p.key("run")]
    check a.sites.len == 2
    for site in a.sites: check erOpaqueCall in site.reasons

  test "binding liveness finds final syntactic use, independent of object reachability":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      function main() returns Int {
        var item = Item { data.value = 42; };
        var alias = ref item;
        var n = alias.data.value;
        return n;
      }
    """)
    let a = inferLifetime(p).liveness[p.key("main")]
    let node = a.graph.blocks[a.graph.entry]
    let facts = a.boundaries.blocks[a.graph.entry].instructions
    let original = node.instructions[0].localId.value
    let alias = node.instructions[1].localId.value
    check original in a.nominalSlots
    check alias in a.nominalSlots
    check original in facts[1].liveBefore
    check original notin facts[1].liveAfter
    check alias in facts[2].liveBefore
    check alias notin facts[2].liveAfter

  test "normal-exit contracts and invariants extend binding liveness":
    let p = analyzeSource("""
      class Item {
        behavior data {
          Int value;
          function get(Item other) returns Int {
            var n = self.data.value;
            return n;
            ensure { result <= other.data.value; }
          }
        }
        invariant { self.data.value > 0; }
      }
      function main() {}
    """)
    let a = inferLifetime(p).liveness[p.methodKeyFor("Item", "get")]
    let m = p.classes.filterIt(it.sourceName == "Item")[0].methods[0]
    let selfId = m.receiverLocalId.value
    let otherId = m.parameters[0].localId.value
    check selfId in a.boundaries.entryContractUses
    check selfId in a.boundaries.blocks[a.graph.entry].beforeTerminal
    check otherId in a.boundaries.blocks[a.graph.entry].beforeTerminal

  test "loop liveness preserves references across continue and break edges":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      function use(Item item) returns Int { return item.data.value; }
      function loop(Item item, Int limit) returns Int {
        var i = 0;
        var total = 0;
        while (i < limit) {
          set i = i + 1;
          if (i == 1) { continue; }
          set total = total + use(item);
          if (total > 100) { break; }
        }
        return total;
      }
      function main() {}
    """)
    let a = inferLifetime(p).liveness[p.key("loop")]
    let itemId = p.fn("loop").parameters[0].localId.value
    var liveEdges = 0
    for i, node in a.graph.blocks:
      if itemId in a.blocks.blocks[i].liveOut: inc liveEdges
    check liveEdges >= 2

  test "explicit suspension seeds preserve live slots and publication separately":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      function pause(Item item) returns Int { return item.data.value; }
      function run(Item a, Item b) returns Int {
        var n = pause(a);
        return b.data.value + n;
      }
      function main() {}
    """)
    let suspension = inferSuspension(p, [p.key("pause")])
    let a = inferLifetime(p, suspension).liveness[p.key("run")]
    let params = p.fn("run").parameters
    var found = false
    for i, node in a.graph.blocks:
      if node.terminal.kind == ctSuspendCall:
        found = true
        check params[0].localId.value in a.blocks.blocks[i].publicationSlots
        check params[1].localId.value in a.blocks.blocks[i].liveAcross
        check params[0].localId.value notin a.blocks.blocks[i].liveAcross
        check node.terminal.resultSlot notin a.blocks.blocks[i].liveAcross
    check found


  test "factory call result is tracked independently of the allocation site":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      class Registry {
        behavior state {
          Item? Registry.saved = none;
          function save(Item incoming) { set Registry.state.saved = ref incoming; }
        }
      }
      function make(Int n) returns Item { return Item { data.value = n; }; }
      function inspect(Item item) returns Int { return item.data.value; }
      function main() returns Int {
        var local = make(1);
        var shared = make(2);
        Registry.state.save(shared);
        return inspect(local);
      }
    """)
    let a = inferEscapes(p)
    let factory = a.callables[p.key("make")]
    check factory.sites[0].kind == iskConstruction
    check factory.sites[0].reasons == {erReturned}
    let sites = a.callables[p.key("main")].sites
    check sites.len == 2
    check sites[0].kind == iskCallResult
    check sites[0].reasons == {}
    check sites[1].kind == iskCallResult
    check sites[1].reasons == {erStored}
    check ("Registry", "state", "saved", true) in sites[1].storedInto

  test "recursive publication preserves all known destination behaviors":
    let p = analyzeSource("""
      class Item { behavior data { Int value; } }
      class Registry {
        behavior first {
          Item? Registry.primary = none;
          function saveFirst(Item incoming) { set Registry.first.primary = ref incoming; }
        }
        behavior second {
          Item? Registry.secondary = none;
          function saveSecond(Item incoming) { set Registry.second.secondary = ref incoming; }
        }
      }
      function a(Item item, Int depth) {
        Registry.first.saveFirst(item);
        if (depth > 0) { b(item, depth - 1); }
      }
      function b(Item item, Int depth) {
        Registry.second.saveSecond(item);
        if (depth > 0) { a(item, depth - 1); }
      }
      function main() {
        var item = Item { data.value = 42; };
        a(item, 2);
      }
    """)
    let a = inferEscapes(p)
    for name in ["a", "b"]:
      let stores = a.callables[p.key(name)].inputs[0].storedInto
      check ("Registry", "first", "primary", true) in stores
      check ("Registry", "second", "secondary", true) in stores
    check a.callables[p.key("main")].sites[0].storedInto.len == 2

  test "lowered structured flow publishes captured identities through scheduler fields":
    let root = currentSourcePath().parentDir.parentDir.parentDir.parentDir.parentDir
    let checked = checkProject(loadModuleProject(
      root / "tests/integration/flow/module.yaml", ptExecutable))
    check checked.success
    if checked.success:
      let a = analyzeLifetime(checked)
      let hierarchy = checked.program.functions.filterIt(
        it.sourceName == "hierarchy" or it.sourceName.endsWith(".hierarchy"))[0]
      let report = a.escapes.callables[functionKey(hierarchy.functionId)]
      let writer = report.inputs.filterIt(it.name == "writer")[0]
      check erStored in writer.reasons
      check erOpaqueCall in writer.reasons
      check writer.storedInto.len > 0
      check writer.storedInto.toSeq.anyIt(it.owner.endsWith(".WorkQueue"))
      let adapters = report.sites.filterIt(
        it.kind == iskConstruction and it.typeName.startsWith("@flow_adapter_"))
      check adapters.len > 0
      for adapter in adapters:
        check erStored in adapter.reasons or erOpaqueCall in adapter.reasons
      check functionKey(hierarchy.functionId) in a.liveness
