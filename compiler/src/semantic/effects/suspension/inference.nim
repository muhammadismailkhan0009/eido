## Least-fixed-point suspension inference over specialized HIR.
## Native blocking calls are not suspension points unless the compiler's
## trusted runtime boundary supplies them as explicit seeds.
import std/[sets, tables]
import ../../../hir/program
import ../../symbols/ids
import call_graph
export call_graph.CallableKey, call_graph.functionKey, call_graph.methodKey

type
  SuspensionSummary* = object
    suspendable: HashSet[CallableKey]
    dynamicSuspendable: HashSet[InterfaceCallKey]

## maySuspend participates in inference processing.
proc maySuspend*(summary: SuspensionSummary, key: CallableKey): bool =
  key in summary.suspendable

## maySuspend participates in inference processing.
proc maySuspend*(summary: SuspensionSummary, id: FunctionId): bool =
  summary.maySuspend(functionKey(id))

## maySuspend participates in inference processing.
proc maySuspend*(summary: SuspensionSummary, id: MethodId): bool =
  summary.maySuspend(methodKey(id))

## mayDispatchSuspend participates in inference processing.
proc mayDispatchSuspend*(summary: SuspensionSummary, owner, name: string): bool =
  (owner, name) in summary.dynamicSuspendable

## inferSuspension participates in inference processing.
proc inferSuspension*(program: HirProgram,
                      seeds: openArray[CallableKey],
                      openWorld = false): SuspensionSummary =
  let graph = buildCallGraph(program)
  var reverse = initTable[CallableKey, seq[CallableKey]]()
  var queue: seq[CallableKey]
  template mark(key: CallableKey) =
    if key notin result.suspendable:
      result.suspendable.incl key
      queue.add key
  for seed in seeds: mark(seed)
  for caller, facts in graph.facts:
    for callee in facts.callees:
      reverse.mgetOrPut(callee, @[]).add caller
    for dynamic in facts.dynamicCalls:
      if openWorld or dynamic notin graph.implementations:
        result.dynamicSuspendable.incl dynamic
        mark(caller)
      else:
        for callee in graph.implementations[dynamic]:
          reverse.mgetOrPut(callee, @[]).add caller
  var cursor = 0
  while cursor < queue.len:
    let key = queue[cursor]
    inc cursor
    for caller in reverse.getOrDefault(key):
      mark(caller)
  for dynamic, implementations in graph.implementations:
    if openWorld:
      result.dynamicSuspendable.incl dynamic
    else:
      for key in implementations:
        if result.maySuspend(key):
          result.dynamicSuspendable.incl dynamic
          break
