import std/[unittest, sets, tables]
import support/compiler_test_support
import hir/[program, declarations, expressions, statements]
import hir/continuations/[lowering, liveness]
import semantic/effects/suspension/inference
import semantic/symbols/ids

## fn participates in continuation lowering test processing.
proc fn(program: HirProgram, name: string): HirFunction =
  for candidate in program.functions:
    if candidate.sourceName == name: return candidate
  raise newException(ValueError, "missing test function " & name)

suite "Continuation lowering":
  test "separates a nested suspension and preserves previously evaluated operands":
    let p = analyzeSource("""
      native function pause(Int value) returns Int;
      function before(Int value) returns Int { return value + 1; }
      function main() returns Int {
        var x = 5;
        return before(x) + pause(10) + x;
      }
    """)
    let summary = inferSuspension(p, [functionKey(p.fn("pause").functionId)])
    let graph = lowerContinuation(p.fn("main"), summary)
    let live = computeLiveness(graph)
    let entry = graph.blocks[graph.entry]
    check entry.terminal.kind == ctSuspendCall
    check entry.instructions.len == 2
    check entry.instructions[1].initializer.kind == hekCall
    check entry.instructions[1].initializer.call.functionName == "before"
    check entry.terminal.call.functionName == "pause"
    let earlier = entry.instructions[1].localId.value
    let x = entry.instructions[0].localId.value
    check earlier in live.blocks[graph.entry].liveAcross
    check x in live.blocks[graph.entry].liveAcross
    check entry.terminal.resultSlot notin live.blocks[graph.entry].liveAcross
    check entry.terminal.resultSlot in live.frameSlots

  test "short-circuit right-hand suspension is only on the required branch":
    let p = analyzeSource("""
      native function pause() returns Bool;
      function checkValue(Bool condition) returns Bool {
        return condition and pause();
      }
      function main() returns Bool { return checkValue(false); }
    """)
    let summary = inferSuspension(p, [functionKey(p.fn("pause").functionId)])
    let graph = lowerContinuation(p.fn("checkValue"), summary)
    let branch = graph.blocks[graph.entry].terminal
    check branch.kind == ctBranch
    check graph.blocks[branch.target].terminal.kind == ctSuspendCall
    check graph.blocks[branch.alternate].terminal.kind == ctJump
    check graph.blocks[branch.alternate].instructions[0].assignedValue.boolValue == false
    discard computeLiveness(graph)

  test "loop backedges preserve live locals and normal-exit contract inputs":
    let p = analyzeSource("""
      native function pause(Int value) returns Int;
      function sum(Int limit) returns Int {
        var i = 0;
        var total = 0;
        while (i < limit) {
          set total = total + pause(i);
          set i = i + 1;
          if (i == 1) { continue; }
          if (total > 100) { break; }
        }
        return total;
        ensure { result >= limit; }
      }
      function main() returns Int { return sum(5); }
    """)
    let summary = inferSuspension(p, [functionKey(p.fn("pause").functionId)])
    let graph = lowerContinuation(p.fn("sum"), summary)
    let live = computeLiveness(graph)
    var found = false
    for index, node in graph.blocks:
      if node.terminal.kind == ctSuspendCall:
        found = true
        var names: HashSet[string]
        for slot in live.blocks[index].liveAcross:
          names.incl graph.slots[slot].sourceName
        check "limit" in names
        check "i" in names
        check "total" in names
        check p.fn("sum").ensureResultLocalId.value notin live.frameSlots
    check found

  test "dynamic call preserves receiver publication and resume result":
    let p = analyzeSource("""
      native function pause(Int value) returns Int;
      interface Operation { function run() returns Int; }
      class Async implements Operation {
        behavior operations {
          Int input;
          function run() returns Int { return pause(self.operations.input); }
        }
      }
      function apply(Operation op) returns Int { return op.run(); }
      function main() returns Int {
        var action = Async { operations.input = 1; };
        return apply(action);
      }
    """)
    let summary = inferSuspension(p, [functionKey(p.fn("pause").functionId)])
    let f = p.fn("apply")
    let graph = lowerContinuation(f, summary)
    let live = computeLiveness(graph)
    check graph.blocks[graph.entry].terminal.kind == ctSuspendMethod
    check f.parameters[0].localId.value in live.blocks[graph.entry].publicationSlots
