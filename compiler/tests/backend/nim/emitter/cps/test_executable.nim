## Standalone: XDG_CACHE_HOME=/tmp/eido-cps-cache nim c -r --out:/tmp/eido-cps-test <this file>
import std/[os, osproc, strutils, tempfiles]
import ../../../../../src/backend/nim/emitter/cps/emitter
import ../../../../../src/backend/nim/emitter/expression_emitter
import ../../../../../src/hir/continuations/lowering
import ../../../../../src/hir/[declarations, expressions, statements, program]
import ../../../../../src/semantic/effects/suspension/inference
import ../../../../../src/semantic/symbols/ids
import ../../../../../src/types/[model, function_result]

## integer participates in test executable processing.
proc integer(n: int64): HirExpr = HirExpr(kind: hekInteger, typ: etInt, intValue: n)
## local participates in test executable processing.
proc local(id: int, name: string): HirExpr =
  HirExpr(kind: hekLocal, typ: etInt, localId: LocalId(id), sourceName: name)
## binary participates in test executable processing.
proc binary(op: HirBinaryOp, a, b: HirExpr, typ = etInt): HirExpr =
  HirExpr(kind: hekBinary, typ: typ, op: op, left: a, right: b)
## call participates in test executable processing.
proc call(id: int, name: string, args: varargs[HirExpr]): HirExpr =
  HirExpr(kind: hekCall, typ: etInt, call: HirCall(functionId: FunctionId(id),
    functionName: name, arguments: @args, result: singleResult(etInt)))
## variable participates in test executable processing.
proc variable(id: int, name: string, value: HirExpr): HirStmt =
  HirStmt(kind: hskVar, localId: LocalId(id), sourceName: name, typ: etInt,
    initializer: value)
## assign participates in test executable processing.
proc assign(id: int, name: string, value: HirExpr): HirStmt =
  HirStmt(kind: hskAssign, targetId: LocalId(id), targetName: name, assignedValue: value)
## returned participates in test executable processing.
proc returned(value: HirExpr): HirStmt = HirStmt(kind: hskReturn, value: value)

let x = local(0, "x")
let child = HirFunction(functionId: FunctionId(1), sourceName: "child",
  parameters: @[HirParameter(localId: LocalId(0), sourceName: "x", typ: etInt)],
  result: singleResult(etInt), ensureResultLocalId: LocalId(9),
  requires: @[binary(hboGreaterEqual, x, integer(0), etBool)],
  ensures: @[binary(hboGreater, local(9, "result"), x, etBool)],
  body: @[returned(binary(hboAdd, call(2, "pause", x), integer(1)))])
let i = local(0, "i")
let total = local(1, "total")
let outer = HirFunction(functionId: FunctionId(0), sourceName: "outer",
  result: singleResult(etInt), ensureResultLocalId: LocalId(-1), body: @[
    variable(0, "i", integer(0)), variable(1, "total", integer(0)),
    HirStmt(kind: hskWhile, whileCondition: binary(hboLess, i, integer(4), etBool), body: @[
      assign(0, "i", binary(hboAdd, i, integer(1))),
      HirStmt(kind: hskIf, condition: binary(hboEqual, i, integer(2), etBool),
        thenBranch: @[HirStmt(kind: hskContinue)]),
      # side() must execute before child suspends, once per iteration.
      assign(1, "total", binary(hboAdd, total,
        binary(hboAdd, call(3, "side", i), call(1, "child", i)))),
      HirStmt(kind: hskIf, condition: binary(hboEqual, i, integer(3), etBool),
        thenBranch: @[HirStmt(kind: hskBreak)])]), returned(total)])
let recursive = HirFunction(functionId: FunctionId(4), sourceName: "recursive",
  parameters: child.parameters, result: singleResult(etInt),
  ensureResultLocalId: LocalId(-1), body: @[
    HirStmt(kind: hskIf, condition: binary(hboGreater, x, integer(0), etBool),
      thenBranch: @[returned(binary(hboAdd,
        call(4, "recursive", binary(hboSubtract, x, integer(1))), integer(1)))],
      elseBranch: @[returned(call(2, "pause", integer(0)))])])
let nodeType = classType("Node")
let node = HirExpr(kind: hekLocal, typ: nodeType, localId: LocalId(0), sourceName: "node")
let identity = HirFunction(functionId: FunctionId(5), sourceName: "identity",
  parameters: @[HirParameter(localId: LocalId(0), sourceName: "node", typ: nodeType)],
  result: singleResult(nodeType), ensureResultLocalId: LocalId(-1), body: @[
    variable(1, "ignored", call(2, "pause", integer(0))), returned(node)])
let flag = HirExpr(kind: hekLocal, typ: etBool, localId: LocalId(0), sourceName: "flag")
let shorted = HirFunction(functionId: FunctionId(6), sourceName: "shorted",
  parameters: @[HirParameter(localId: LocalId(0), sourceName: "flag", typ: etBool)],
  result: singleResult(etBool), ensureResultLocalId: LocalId(-1), body: @[
    returned(binary(hboAnd, flag,
      binary(hboEqual, call(2, "pause", integer(1)), integer(10), etBool), etBool))])
let summary = inferSuspension(HirProgram(functions: @[outer, child, recursive, identity, shorted]),
  @[functionKey(FunctionId(2))])
## launch participates in test executable processing.
proc launch(term: ContinuationTerm, destination: string): string =
  doAssert term.kind == ctSuspendCall
  let argument = renderExpr(term.call.arguments[0])
  case term.call.functionId.value
  of 1:
    "current = childStart(raw, " & destination & ", raw.roots, " & argument & ")\nreturn caContinue"
  of 4:
    "current = recursiveStart(raw, " & destination & ", raw.roots, " & argument & ")\nreturn caContinue"
  of 2:
    "pending = " & destination & "\npendingValue = " & argument &
      " * 10\ninc parks\nreturn caPark"
  else: raise newException(ValueError, "unexpected suspended call")
let root = currentSourcePath().parentDir.parentDir.parentDir.parentDir.parentDir.parentDir
let runtimePath = root.parentDir / "stdlib/native/nim/eido_cps"
var source = "import \"" & runtimePath & "\"\n"
source.add """
type eido_class_Node = int64
var rootCount, cleanupCount: int
proc roots(frame: ptr CpsFrame, slot: pointer, id: int, register: bool) {.nimcall, raises: [].} =
  doAssert slot != nil and $frame.layout == "identity"
  if register: inc rootCount
  else: dec rootCount
var pending: ptr int64
var pendingValue: int64
var parks, sides: int
proc eido_fn_3_side(x: int64): int64 =
  inc sides
  doAssert parks == sides - 1
  x * 100
"""
source.add emitContinuation(lowerContinuation(child, summary),
  CpsEmissionOptions(name: "child", resultType: child.result, parameters: @[0], launch: launch))
source.add emitContinuation(lowerContinuation(outer, summary),
  CpsEmissionOptions(name: "outer", resultType: outer.result, launch: launch))
# Recursive launch refers to its entry before the definition.
source.add "proc recursiveStart*(parent: ptr CpsFrame, destination: ptr int64, roots: CpsRootHook, p0: int64): ptr CpsFrame\n"
source.add emitContinuation(lowerContinuation(recursive, summary),
  CpsEmissionOptions(name: "recursive", resultType: recursive.result, parameters: @[0], launch: launch))
source.add emitContinuation(lowerContinuation(identity, summary),
  CpsEmissionOptions(name: "identity", resultType: identity.result, parameters: @[0],
    launch: launch, cleanup: "inc cleanupCount"))
source.add emitContinuation(lowerContinuation(shorted, summary),
  CpsEmissionOptions(name: "shorted", resultType: shorted.result, parameters: @[0], launch: launch))
source.add """
var answer: int64
var current = outerStart(nil, addr answer, nil)
doAssert not runCps(current)
doAssert parks == 1 and sides == 1
pending[] = pendingValue
doAssert not runCps(current)
doAssert parks == 2 and sides == 2
pending[] = pendingValue
doAssert runCps(current)
doAssert current == nil and answer == 442
# Cancel a parked nested chain, then repeatedly exercise fresh allocations.
current = outerStart(nil, addr answer, nil)
doAssert not runCps(current)
cancelCps(current)
doAssert current == nil
for iteration in 0..<100:
  parks = 0
  sides = 0
  current = outerStart(nil, addr answer, nil)
  while not runCps(current): pending[] = pendingValue
  doAssert answer == 442
# Contract failure unwinds child and parent without running normal ensures.
current = childStart(nil, addr answer, nil, -1)
try:
  discard runCps(current)
  doAssert false
except AssertionDefect:
  doAssert current == nil
parks = 0
current = recursiveStart(nil, addr answer, nil, 5000)
doAssert not runCps(current)
doAssert parks == 1
pending[] = pendingValue
doAssert runCps(current)
doAssert answer == 5000
# Stable root addresses remain registered while suspended; return publishes to
# caller-owned destination before deregistration. Cancellation removes both roots.
current = identityStart(nil, addr answer, roots, 77)
doAssert rootCount == 2
doAssert not runCps(current)
doAssert rootCount == 2
pending[] = pendingValue
doAssert runCps(current)
doAssert answer == 77 and rootCount == 0 and cleanupCount == 1
current = identityStart(nil, addr answer, roots, 88)
doAssert not runCps(current)
cancelCps(current)
doAssert rootCount == 0 and cleanupCount == 2
var booleanAnswer: bool
parks = 0
current = shortedStart(nil, addr booleanAnswer, nil, false)
doAssert runCps(current)
doAssert not booleanAnswer and parks == 0
current = shortedStart(nil, addr booleanAnswer, nil, true)
doAssert not runCps(current)
doAssert parks == 1
pending[] = pendingValue
doAssert runCps(current)
doAssert booleanAnswer
# Task-local arena exercises deep chains, reuse, cancellation and destruction.
var arena: CpsArena
activeCpsArena = addr arena
parks = 0
current = recursiveStart(nil, addr answer, nil, 5000)
activeCpsArena = nil
doAssert not runCps(current)
pending[] = pendingValue
doAssert runCps(current) and answer == 5000
activeCpsArena = addr arena
current = identityStart(nil, addr answer, roots, 99)
activeCpsArena = nil
doAssert not runCps(current)
cancelCps(current)
doAssert current == nil and rootCount == 0
releaseCpsArena(arena)
echo "generated CPS passed: order, loop, branch, nested return, park, cancel, contracts, 5000 calls, roots, short circuit, arena"
"""
let dir = createTempDir("eido-cps-", "")
let generated = dir / "generated.nim"
writeFile(generated, source)
let command = "XDG_CACHE_HOME=/tmp/eido-cps-cache nim c -r --hints:off " &
  getEnv("EIDO_CPS_NIM_FLAGS") & " --nimcache:" &
  quoteShell(dir / "cache") & " --out:" & quoteShell(dir / "generated") & " " & quoteShell(generated)
let execution = execCmdEx(command)
if execution.exitCode != 0:
  echo execution.output
  echo "Generated source: ", generated
  quit(1)
echo execution.output.strip
removeDir(dir)
