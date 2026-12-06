## Behavior structure is checked even when a generic template is never instantiated.
import std/sets
import ../../diagnostics/errors
import ../../frontend/ast/declarations

## Checks unique behavior declarations, valid direct dependencies and member membership.
proc validateBehaviorShape*(source: ClassDecl) =
  var behaviorNames = initHashSet[string]()
  for behavior in source.behaviors:
    if behavior.name in behaviorNames:
      failAt(behavior.span, "duplicate behavior '" & behavior.name & "'")
    behaviorNames.incl behavior.name
  for behavior in source.behaviors:
    var dependencies = initHashSet[string]()
    for dependency in behavior.uses:
      if dependency notin behaviorNames:
        failAt(behavior.span, "unknown behavior dependency '" & dependency & "'")
      if dependency == behavior.name or dependency in dependencies:
        failAt(behavior.span, "redundant behavior dependency '" & dependency & "'")
      dependencies.incl dependency
  for field in source.fields:
    if field.behaviorName notin behaviorNames:
      failAt(field.span, "class field must belong to a declared behavior")
  for meth in source.methods & source.layoutConfigMethods:
    if meth.behaviorName notin behaviorNames:
      failAt(meth.span, "class method must belong to a declared behavior")
