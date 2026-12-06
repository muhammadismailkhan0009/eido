import std/[sets, tables, algorithm]
import project/model
import project/modules/loader
import tooling/compiler_service
import hir/reachability
import types/[model, storage]
import backend/nim/emitter/[worker_bridge_emitter, cps_bridge_emitter]
import semantic/effects/behavior_effects

for manifest in ["tests/integration/maps/module.yaml", "examples/enterprise_demo/module.yaml", "examples/one_billion_rows/module.yaml", "tests/integration/flow/module.yaml"]:
  let checked = checkProject(loadModuleProject(manifest, ptExecutable))
  doAssert checked.success
  let p = reachableProgram(checked.program)
  let effects = inferBehaviorEffects(p)
  var totalClasses, referenceClasses, multiGroupClasses, writePairs, favorablePairs, whole, grouped: int
  var counts: Table[string, Table[string,int]]
  var refs: HashSet[FieldEffectKey]
  for cls in p.classes:
    if cls.representation.kind != vrNone or isConcreteStorageTypeName(cls.sourceName): continue
    inc totalClasses
    for field in cls.fields:
      if field.typ.kind == etkInterface or
          (field.typ.kind == etkClass and not isConcreteStorageTypeName(field.typ.className)):
        counts.mgetOrPut(cls.sourceName, initTable[string,int]()).mgetOrPut(field.behaviorName,0) += 1
        refs.incl (cls.sourceName, field.behaviorName, field.sourceName, false)
    if cls.sourceName in counts:
      inc referenceClasses
      if counts[cls.sourceName].len > 1:
        inc multiGroupClasses
        var groups: seq[string]
        for name,n in counts[cls.sourceName]: groups.add name & "=" & $n
        groups.sort()
        echo "  split: ", cls.sourceName, " ", groups
  for key,facts in effects.facts:
    var touched: Table[string,HashSet[string]]
    for field in facts.direct.writes:
      if field in refs:
        touched.mgetOrPut(field.owner,initHashSet[string]()).incl field.behaviorName
    for owner,groups in touched:
      var n, m: int
      for group,count in counts[owner]:
        n += count
        if group in groups: m += count
      inc writePairs
      if m<n: inc favorablePairs
      whole += n
      grouped += m
  echo manifest, " | ordinary classes=",totalClasses, " | reference-bearing=",referenceClasses,
    " | multi-reference-behavior=",multiGroupClasses, " | direct writer/type pairs=",writePairs,
    " | favorable=",favorablePairs, " | hypothetical descriptor visits=",whole,"->",grouped,
    " | worker=",p.hasWorkerBridge," | cps=",p.hasTaskRunner
