## Backend-neutral lifetime inspection for checked HIR. No memory policy
## changes or root registration/removal are performed here.
import std/[sets, tables]
import ../../hir/[declarations, program]
import ../../hir/continuations/[lowering, liveness]
import ../effects/suspension/inference
import escape_analysis
export escape_analysis, lowering, liveness

type
  CallableLiveness* = object
    graph*: ContinuationGraph
    blocks*: ContinuationLiveness
    boundaries*: InstructionLivenessReport
    nominalSlots*: HashSet[int]
  LifetimeAnalysis* = object
    escapes*: EscapeAnalysis
    liveness*: Table[CallableKey, CallableLiveness]

## Collects continuation liveness and nominal-slot information for one callable.
proc inspectGraph(graph: ContinuationGraph): CallableLiveness =
  result.graph = graph
  result.blocks = computeLiveness(graph)
  result.boundaries = computeInstructionLiveness(graph, result.blocks)
  for id, slot in graph.slots:
    if slot.typ.isNominalIdentity: result.nominalSlots.incl id

## Builds on-demand escape and instruction-liveness reports for checked HIR.
proc inferLifetime*(program: HirProgram,
    suspension = SuspensionSummary()): LifetimeAnalysis =
  ## The optional summary allows callers to use their known suspension seeds.
  ## The default models ordinary control flow, including explicit lowered flow
  ## adapters, without claiming additional calls are suspension points.
  result.escapes = inferEscapes(program)
  for fn in program.functions:
    if not fn.isNative:
      result.liveness[functionKey(fn.functionId)] =
        inspectGraph(lowerContinuation(fn, suspension))
  for cls in program.classes:
    for meth in cls.methods:
      if not meth.isNative:
        result.liveness[methodKey(meth.methodId)] =
          inspectGraph(lowerContinuation(meth, suspension, cls.invariants.len > 0))
