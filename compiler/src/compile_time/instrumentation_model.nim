## Defines policy-selected bindings from generic program events to ordinary Eido methods.
## Memory strategies choose bindings; the compiler only exposes semantic event points.

type
  CompileTimeInstrumentationPlan* = object
    bindingEnter*: string
    bindingWrite*: string
    bindingLeave*: string
    metadataType*: string
    metadataField*: string
    objectAcquire*: string
    temporaryEnter*: string
    temporaryLeave*: string
    statementBoundary*: string
    invariantEnter*: string
    invariantLeave*: string
    invariantClear*: string
    programExit*: string
    contextEnter*: string
    contextLeave*: string
    contextSuspend*: string
    contextResume*: string
    concurrentExecution*: bool
    parallelBindings*: bool
    collectionRequested*: string
    bindingAddressEnter*: string

## Reports whether a selected policy requires any target-side instrumentation.
proc isEmpty*(plan: CompileTimeInstrumentationPlan): bool =
  plan.bindingEnter.len == 0 and
    plan.bindingWrite.len == 0 and
    plan.bindingLeave.len == 0 and
    plan.metadataType.len == 0 and
    plan.metadataField.len == 0 and
    plan.objectAcquire.len == 0 and
    plan.temporaryEnter.len == 0 and
    plan.temporaryLeave.len == 0 and
    plan.statementBoundary.len == 0 and
    plan.invariantEnter.len == 0 and
    plan.invariantLeave.len == 0 and
    plan.invariantClear.len == 0 and
    plan.programExit.len == 0 and
    plan.contextEnter.len == 0 and
    plan.contextLeave.len == 0 and
    plan.contextSuspend.len == 0 and
    plan.contextResume.len == 0 and
    not plan.concurrentExecution and not plan.parallelBindings and
    plan.collectionRequested.len == 0 and plan.bindingAddressEnter.len == 0


## A policy must explicitly opt into concurrent execution and supply the full
## context lifecycle. The scheduler must still establish actual safe boundaries.
proc supportsConcurrentExecution*(plan: CompileTimeInstrumentationPlan): bool =
  plan.concurrentExecution and
    plan.contextEnter.len > 0 and plan.contextLeave.len > 0 and
    plan.contextSuspend.len > 0 and plan.contextResume.len > 0

## requireConcurrentExecution participates in instrumentation model processing.
proc requireConcurrentExecution*(plan: CompileTimeInstrumentationPlan) =
  if not plan.supportsConcurrentExecution:
    raise newException(ValueError,
      "selected memory policy does not support concurrent execution")

## A context-only custom policy may still be used by sequential applications.
## Managed workers and continuations additionally require a complete root ABI.
proc supportsManagedConcurrentExecution*(plan: CompileTimeInstrumentationPlan): bool =
  plan.supportsConcurrentExecution and
    plan.bindingEnter.len > 0 and plan.bindingWrite.len > 0 and plan.bindingLeave.len > 0
