## Source-level structured-flow hazard inspection. Deliberately advisory:
## declaration effects are not receiver points-to sets or lockset proofs.
## Never use a clean report as proof of data-race freedom.
import std/[sets, tables, algorithm]
import ../../hir/[program, expressions]
import ../effects/behavior_effects
import ../effects/suspension/call_graph
import ../../diagnostics/model
import storage_effects

type
  FlowTaskSafety* = object
    site*: FlowSubmission
    effects*: BehavioralEffects
    storageReads*, storageWrites*, storageReleases*: HashSet[FieldEffectKey]
    opaqueStorage*: bool
  FlowConflict* = object
    first*, second*: int
    field*: FieldEffectKey
    backingStorage*: bool
  ConcurrencySafetyReport* = object
    tasks*: seq[FlowTaskSafety]
    conflicts*: seq[FlowConflict]
    orderedPairs*: int
    comparedPairs*: int
    diagnostics*: seq[CompilerDiagnostic]

## Merges possible field reads, writes and uncertainties into a task summary.
proc includeEffects(dst: var BehavioralEffects, src: BehavioralEffects) =
  for f in src.reads: dst.reads.incl f
  for f in src.writes: dst.writes.incl f
  dst.unknown = dst.unknown + src.unknown

## Obtains conservative effects for the original resolved flow task target.
proc targetEffects(site: FlowSubmission, effects: BehavioralEffectAnalysis,
    graph: CallGraph): BehavioralEffects =
  # Use original task target, not adapter.run: argument evaluation, scheduler
  # publication and result wrapping are not part of this user task's body.
  if not site.functionCall.isNil:
    let c = site.functionCall
    let key = functionKey(c.functionId)
    if key in effects.transitive: result.includeEffects(effects.transitive[key])
    else: result.unknown.incl ueMissingCallee
    if c.isNative: result.unknown.incl ueNative
  elif not site.methodCall.isNil:
    let c = site.methodCall
    if c.dispatchKind == hmdInterface:
      result.unknown.incl ueInterfaceDispatch
      for key in graph.implementations.getOrDefault((c.ownerType.interfaceName, c.methodName)):
        if key in effects.transitive: result.includeEffects(effects.transitive[key])
        else: result.unknown.incl ueMissingCallee
    else:
      let key = methodKey(c.methodId)
      if key in effects.transitive: result.includeEffects(effects.transitive[key])
      else: result.unknown.incl ueMissingCallee
    if c.isNative: result.unknown.incl ueNative
  else: result.unknown.incl ueMissingCallee

## Formats a behavior-qualified declaration name for safety diagnostics.
proc fieldLabel(field: FieldEffectKey): string =
  field.owner & "." & field.behaviorName & "." & field.member

## Finds declaration-level field overlaps involving at least one write.
proc conflictFields(a,b: BehavioralEffects): seq[FieldEffectKey] =
  var matches: HashSet[FieldEffectKey]
  for field in a.writes:
    if field in b.reads or field in b.writes: matches.incl field
  for field in b.writes:
    if field in a.reads: matches.incl field
  for field in matches: result.add field
  result.sort(proc(a,b: FieldEffectKey): int = cmp(a.fieldLabel,b.fieldLabel))

## Reports possible overlapping effects of unordered lexical flow submissions.
proc inspectConcurrency*(program: HirProgram): ConcurrencySafetyReport =
  if program.flowSubmissions.len == 0: return
  let effects = inferBehaviorEffects(program)
  let graph = buildCallGraph(program)
  let storage = inferStorageEffects(program)
  var indices: Table[tuple[owner: string, id: int],int]
  var groups: Table[tuple[owner: string, id: int],seq[int]]
  for site in program.flowSubmissions:
    let i = result.tasks.len
    indices[(site.owner,site.taskId)] = i
    groups.mgetOrPut((site.owner,site.scopeId),@[]).add i
    let e = targetEffects(site,effects,graph)
    var task = FlowTaskSafety(site:site,effects:e)
    var targets: seq[CallableKey]
    if not site.functionCall.isNil: targets.add functionKey(site.functionCall.functionId)
    elif not site.methodCall.isNil:
      let c = site.methodCall
      if c.dispatchKind == hmdInterface:
        targets = graph.implementations.getOrDefault((c.ownerType.interfaceName,c.methodName))
      else: targets.add methodKey(c.methodId)
    for key in targets:
      let raw = storage.getOrDefault(key)
      task.storageReads = task.storageReads + fieldOrigins(raw.reads)
      task.storageWrites = task.storageWrites + fieldOrigins(raw.writes)
      task.storageReleases = task.storageReleases + fieldOrigins(raw.releases)
      task.opaqueStorage = task.opaqueStorage or raw.opaque
    result.tasks.add task
    if e.unknown != {} or task.opaqueStorage:
      result.diagnostics.add initDiagnostic("EIDO5101",dsWarning,
        "flow task '" & site.targetName & "' has unverified effects " & $e.unknown &
        (if task.opaqueStorage: " and opaque Storage access" else: "") &
        "; independence cannot be established by this analysis",site.span)
  # Only direct readiness edges actually emitted by the lowerer are trusted.
  # A repeated site can represent different iterations; do not infer ordering.
  var predecessors: seq[HashSet[int]]
  predecessors.setLen(result.tasks.len)
  for i,t in result.tasks:
    if t.site.repeated: continue
    for dependency in t.site.dependencies:
      let key = (t.site.owner,dependency)
      if key notin indices: continue
      let j = indices[key]
      if j >= i or result.tasks[j].site.repeated: continue
      predecessors[i].incl j
      for ancestor in predecessors[j]: predecessors[i].incl ancestor
  proc recordPair(report: var ConcurrencySafetyReport, i,j: int) =
    let a = report.tasks[i]
    let b = report.tasks[j]
    if i != j and (i in predecessors[j] or j in predecessors[i]):
      inc report.orderedPairs
      return
    inc report.comparedPairs
    var ae = a.effects
    var be = b.effects
    ae.reads = ae.reads + a.storageReads
    ae.writes = ae.writes + a.storageWrites
    be.reads = be.reads + b.storageReads
    be.writes = be.writes + b.storageWrites
    for field in conflictFields(ae,be):
      let backing = field in a.storageWrites or field in b.storageWrites
      report.conflicts.add FlowConflict(first:i,second:j,field:field,backingStorage:backing)
      let qualification = if field.classOwned:
        "shared class-owned field" else: "instance field (receivers may alias)"
      let source = if i == j: "repeated task '" & a.site.targetName & "'"
        else: "tasks '" & a.site.targetName & "' and '" & b.site.targetName & "'"
      report.diagnostics.add initDiagnostic("EIDO5100",dsWarning,
        source & " may have overlapping accesses to " & qualification & " " &
        field.fieldLabel & (if backing: " (including Storage backing)" else: "") &
        "; verify synchronization or disjoint ownership",
        b.site.span)
  # Deterministic source traversal order; compare siblings in the same lexical
  # scope. Branch exclusivity, locksets and submitter accesses are not modeled.
  for i,t in result.tasks:
    if t.site.repeated: result.recordPair(i,i)
    for j in groups[(t.site.owner,t.site.scopeId)]:
      if j > i: result.recordPair(i,j)
