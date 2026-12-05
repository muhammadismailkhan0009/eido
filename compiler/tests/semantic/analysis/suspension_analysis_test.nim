import std/unittest
import support/compiler_test_support
import semantic/effects/suspension/inference
import hir/program
import semantic/symbols/ids

## functionId participates in suspension analysis test processing.
proc functionId(program: HirProgram, name: string): FunctionId =
  for fn in program.functions:
    if fn.sourceName == name: return fn.functionId
  raise newException(ValueError, "missing test function " & name)

## methodId participates in suspension analysis test processing.
proc methodId(program: HirProgram, owner, name: string): MethodId =
  for cls in program.classes:
    if cls.sourceName == owner:
      for meth in cls.methods:
        if meth.sourceName == name: return meth.methodId
  raise newException(ValueError, "missing test method " & owner & "." & name)

suite "Suspension inference":
  test "explicit seed propagates through recursion and nested expression calls":
    let p = analyzeSource("""
      native function pause(Int value) returns Int;
      native function blocking(Int value) returns Int;
      function plain(Int value) returns Int { return blocking(value); }
      function a(Int count) returns Int {
        if (count > 0) { return b(count - 1); }
        return pause(1);
      }
      function b(Int count) returns Int { return a(count) + 2; }
      function main() returns Int { return b(3) + plain(4); }
    """)
    let summary = inferSuspension(p, [functionKey(p.functionId("pause"))])
    check summary.maySuspend(p.functionId("a"))
    check summary.maySuspend(p.functionId("b"))
    check summary.maySuspend(p.functionId("main"))
    check not summary.maySuspend(p.functionId("plain"))
    check not summary.maySuspend(p.functionId("blocking"))

  test "propagates through interface inheritance but not unrelated same-named methods":
    let p = analyzeSource("""
      native function pause(Int value) returns Int;
      interface Operation { function run() returns Int; }
      interface Child extends Operation { function extra() returns Int; }
      class Async implements Child {
        behavior operations {
          Int input;
          function run() returns Int { return pause(self.operations.input); }
          function extra() returns Int { return self.operations.input; }
        }
      }
      class Sync {
        behavior operations {
          Int input;
          function run() returns Int { return self.operations.input; }
        }
      }
      function apply(Operation operation) returns Int { return operation.run(); }
      function main() returns Int {
        var action = Async { operations.input = 1; };
        return apply(action);
      }
    """)
    let summary = inferSuspension(p, [functionKey(p.functionId("pause"))])
    check summary.maySuspend(p.methodId("Async", "run"))
    check summary.mayDispatchSuspend("Operation", "run")
    check summary.maySuspend(p.functionId("apply"))
    check summary.maySuspend(p.functionId("main"))
    check not summary.maySuspend(p.methodId("Sync", "run"))
    check not summary.maySuspend(p.methodId("Async", "extra"))

  test "closed-world synchronous dispatch remains direct, open-world remains conservative":
    let p = analyzeSource("""
      interface Operation { function run() returns Int; }
      class Sync implements Operation {
        behavior operations {
          Int input;
          function run() returns Int { return self.operations.input; }
        }
      }
      function apply(Operation operation) returns Int { return operation.run(); }
      function main() returns Int {
        var action = Sync { operations.input = 1; };
        return apply(action);
      }
    """)
    let direct = inferSuspension(p, [])
    let open = inferSuspension(p, [], openWorld = true)
    check not direct.maySuspend(p.functionId("apply"))
    check open.maySuspend(p.functionId("apply"))
    check open.maySuspend(p.functionId("main"))
