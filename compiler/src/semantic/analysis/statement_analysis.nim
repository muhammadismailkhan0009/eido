## Checks statement rules and lowers statements to resolved HIR. Example: `notify(10);` becomes a resolved call statement, while `return;` is checked against a no-result function.

import ../../diagnostics/errors
import ../../frontend/ast/statements as astStatements
import ../../frontend/ast/expressions as astExpressions
import ../../hir/statements as hirStatements
import ../../hir/expressions
import ../../types/model
import ../../types/function_result
import ../../types/storage
import ../symbols/model
import ../symbols/ids
import ../symbols/functions
import ../symbols/nominals
import ../symbols/scope
import expression_analysis
import storage_value_provenance
import optional_paths
import typed_region_facts

## Checks one AST statement and lowers it to HIR.
## Example: conditional branches recursively reuse the same statement-analysis entry point.
proc analyzeStmt*(
  stmt: astStatements.Stmt,
  locals: var LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols,
  functionResult: FunctionResult,
  loopDepth: int = 0
): hirStatements.HirStmt

include statement/scoped_blocks
include statement/conditional_statements
include statement/while_statements
include statement/for_statements
include statement/loop_control_statements
include statement/class_relationship_mutation

## Returns the known backing local for a Storage view/slice/placement initializer.
proc storageBorrowOwner(
  source: astExpressions.Expr,
  analyzed: HirExpr,
  locals: LocalScope
): string =
  if analyzed.typ.kind != etkClass or
      not isConcreteStorageTypeName(analyzed.typ.className) or
      source.kind != astExpressions.ekMethodCall or
      source.methodName notin ["view", "viewAt", "slice", "reserveAt"] or
      source.methodArguments.len == 0:
    return ""

  let origin = source.methodArguments[0]
  if origin.kind != astExpressions.ekIdentifier or
      not locals.contains(origin.name):
    return ""

  let originSymbol = locals.get(origin.name)
  if originSymbol.storageValueProvenance == svpBorrowed and
      originSymbol.storageBorrowOwner.len > 0:
    return originSymbol.storageBorrowOwner
  origin.name


## Checks one AST statement and lowers it to HIR. Example: `set b = a;` verifies `b` exists, checks types, and stores resolved mutation HIR.
proc analyzeCoreStmt(
  stmt: astStatements.Stmt,
  locals: var LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols,
  functionResult: FunctionResult,
  loopDepth: int = 0
): hirStatements.HirStmt =
  case stmt.kind
  of skExtension:
    failAt(stmt.span, "unexpanded statement syntax reached semantic analysis")
  of astStatements.skVar:
    if locals.contains(stmt.name):
      let existing = locals.get(stmt.name)
      case existing.kind
      of bkReceiver:
        failAt(stmt.span, "local name 'self' is reserved for the current receiver")
      of bkField:
        failAt(
          stmt.span,
          "local '" & stmt.name & "' conflicts with class field"
        )
      of bkParameter:
        failAt(
          stmt.span,
          "local '" & stmt.name & "' conflicts with parameter"
        )
      of bkVariable:
        failAt(stmt.span, "duplicate local '" & stmt.name & "'")

    let initializer =
      if stmt.initializer.kind == astExpressions.ekClassRelation:
        analyzeClassValueRelation(
          stmt.initializer,
          locals,
          functions,
          classes
        )
      else:
        analyzeExpr(stmt.initializer, locals, functions, classes)

    if initializer.typ.kind == etkClass and (
        stmt.initializer.kind notin {
          astExpressions.ekConstruct,
          astExpressions.ekCall,
          astExpressions.ekMethodCall,
          astExpressions.ekClassRelation
        } or isStorageIdentityRead(stmt.initializer)
    ):
      failAt(
        stmt.initializer.span,
        "existing class local binding requires explicit copy or ref"
      )

    if initializer.typ.kind notin {etkClass, etkFunction} and
        stmt.initializer.kind == astExpressions.ekIdentifier:
      failAt(
        stmt.initializer.span,
        "bare identifier initializer remains unsupported"
      )

    let localId = locals.nextLocalId()
    let symbol = LocalSymbol(
      id: localId,
      name: stmt.name,
      typ: initializer.typ,
      kind: bkVariable,
      span: stmt.span,
      classValueProvenance:
        classValueProvenance(stmt.initializer, initializer, locals),
      storageValueProvenance:
        classifyStorageValue(
          stmt.initializer, initializer, locals, functions, classes
        ),
      storageBorrowOwner:
        storageBorrowOwner(stmt.initializer, initializer, locals),
      storageReleased: false
    )
    locals.add(stmt.name, symbol)

    HirStmt(
      kind: hskVar,
      span: stmt.span,
      localId: localId,
      sourceName: stmt.name,
      typ: initializer.typ,
      initializer: initializer
    )

  of astStatements.skAssign:
    case stmt.target.kind
    of astExpressions.ekIdentifier:
      let targetName = stmt.target.name
      if not locals.contains(targetName):
        failAt(stmt.span, "unknown set target '" & targetName & "'")

      let target = locals.get(targetName)
      case target.kind
      of bkReceiver:
        failAt(stmt.span, "'self' cannot be replaced with set")
      of bkParameter:
        failAt(stmt.span, "parameters cannot be mutated with set")
      of bkField:
        failAt(
          stmt.span,
          "own field '" & target.name & "' must be mutated through self." &
            target.name
        )
      of bkVariable:
        if target.typ.kind == etkClass and
            isConcreteStorageTypeName(target.typ.className) and
            target.storageValueProvenance == svpOwned and
            not target.storageReleased:
          failAt(
            stmt.span,
            "owning Storage must be released before its local binding can be replaced"
          )

        let isStorage = target.typ.kind == etkClass and
          isConcreteStorageTypeName(target.typ.className)
        if isStorage and stmt.assignedValue.kind notin {
            astExpressions.ekCall, astExpressions.ekMethodCall
        }:
          failAt(stmt.assignedValue.span,
            "Storage replacement requires an allocation or view result, not a descriptor copy")

        let value =
          if target.typ.kind == etkClass and not isStorage:
            analyzeClassRelationshipMutationValue(
              stmt.assignedValue,
              target.typ,
              locals,
              functions,
              classes
            )
          else:
            analyzeExprExpected(
              stmt.assignedValue,
              target.typ,
              locals,
              functions,
              classes
            )

        if target.typ.kind == etkClass:
          var updatedTarget = target
          updatedTarget.classValueProvenance = classValueProvenance(
            stmt.assignedValue,
            value,
            locals
          )
          updatedTarget.storageValueProvenance = classifyStorageValue(
            stmt.assignedValue,
            value,
            locals,
            functions,
            classes
          )
          updatedTarget.storageBorrowOwner = storageBorrowOwner(
            stmt.assignedValue,
            value,
            locals
          )
          updatedTarget.storageReleased = false
          locals.add(target.name, updatedTarget)

        HirStmt(
          kind: hskAssign,
          span: stmt.span,
          targetId: target.id,
          targetName: target.name,
          assignedValue: value
        )

    of astExpressions.ekFieldAccess:
      let target = analyzeExpr(stmt.target, locals, functions, classes)

      if target.kind == hekClassFieldAccess:
        let value =
          if target.typ.kind == etkClass and
              not isConcreteStorageTypeName(target.typ.className):
            analyzeClassRelationshipMutationValue(
              stmt.assignedValue,
              target.typ,
              locals,
              functions,
              classes
            )
          else:
            analyzeExprExpected(
              stmt.assignedValue,
              target.typ,
              locals,
              functions,
              classes
            )
        return HirStmt(
          kind: hskClassFieldSet,
          span: stmt.span,
          classFieldOwner: target.classFieldOwner,
          classFieldName: target.classFieldName,
          classFieldValue: value
        )

      if not locals.contains("self") or target.kind != hekFieldAccess or
          target.target.kind != hekLocal or
          target.target.localId.value != locals.get("self").id.value:
        failAt(
          stmt.target.span,
          "instance field mutation requires a self.<field> target"
        )

      if target.kind == hekFieldAccess and target.target.typ.isDefinedValue:
        failAt(stmt.span, "inline value receiver is immutable; return a new value instead")
      if target.kind != hekFieldAccess or target.target.kind != hekLocal:
        raise newException(
          ValueError,
          "semantic invariant: self field set did not resolve to field access"
        )

      let value =
        if target.typ.kind == etkClass:
          analyzeClassRelationshipMutationValue(
            stmt.assignedValue,
            target.typ,
            locals,
            functions,
            classes
          )
        else:
          analyzeExprExpected(
            stmt.assignedValue,
            target.typ,
            locals,
            functions,
            classes
          )

      HirStmt(
        kind: hskFieldSet,
        span: stmt.span,
        receiverId: target.target.localId,
        fieldName: target.sourceFieldName,
        fieldValue: value
      )

    else:
      failAt(
        stmt.target.span,
        "set target must be a mutable local or own field through self"
      )

  of astStatements.skCall:
    case stmt.call.kind
    of astExpressions.ekCall:
      HirStmt(
        kind: hskCall,
        span: stmt.span,
        call: analyzeCall(stmt.call, locals, functions, classes)
      )
    of astExpressions.ekMethodCall:
      let invocation = analyzeMemberInvocation(stmt.call, locals, functions, classes)
      if not invocation.functionCall.isNil:
        return HirStmt(kind: hskCall, span: stmt.span, call: invocation.functionCall)
      let methodCall = invocation.methodCall
      if methodCall.dispatchKind == hmdClass and methodCall.ownerType.kind == etkClass and
          isConcreteStorageTypeName(methodCall.ownerType.className) and
          stmt.call.methodName == "release" and
          stmt.call.methodArguments.len == 1 and
          stmt.call.methodArguments[0].kind == astExpressions.ekIdentifier:
        locals.markStorageReleased(stmt.call.methodArguments[0].name)
      HirStmt(
        kind: hskMethodCall,
        span: stmt.span,
        methodCall: methodCall
      )
    else:
      raise newException(
        ValueError,
        "semantic invariant: call statement has non-call expression"
      )

  of astStatements.skReturn:
    case functionResult.kind
    of frNone:
      if not stmt.value.isNil:
        failAt(stmt.span, "function does not return a value; use 'return;'")
      HirStmt(
        kind: hskReturn,
        span: stmt.span,
        value: nil
      )

    of frSingle:
      if stmt.value.isNil:
        failAt(
          stmt.span,
          "function must return " & functionResult.typ.displayName
        )

      if stmt.value.kind == astExpressions.ekClassRelation:
        failAt(
          stmt.value.span,
          "copy/ref cannot be used directly in return statements"
        )

      let returnValue = analyzeExprExpected(
        stmt.value,
        functionResult.typ,
        locals,
        functions,
        classes
      )

      if functionResult.typ.kind == etkClass and
          not isConcreteStorageTypeName(functionResult.typ.className) and
          stmt.value.kind != astExpressions.ekNone and
          classValueProvenance(stmt.value, returnValue, locals) != cvpDetached:
        failAt(
          stmt.value.span,
          "class return must produce a fresh/detached object"
        )

      HirStmt(
        kind: hskReturn,
        span: stmt.span,
        value: returnValue
      )

  of astStatements.skIf:
    analyzeConditional(
      stmt,
      locals,
      functions,
      classes,
      functionResult,
      loopDepth
    )

  of astStatements.skExists:
    analyzeExists(
      stmt,
      locals,
      functions,
      classes,
      functionResult,
      loopDepth
    )

  of astStatements.skWhile:
    analyzeWhile(
      stmt,
      locals,
      functions,
      classes,
      functionResult,
      loopDepth
    )

  of astStatements.skFor:
    analyzeFor(
      stmt,
      locals,
      functions,
      classes,
      functionResult,
      loopDepth
    )

  of astStatements.skBreak, astStatements.skContinue:
    analyzeLoopControl(stmt, loopDepth)

## Flow annotations are not part of ordinary value typing. The checked calls
## are lowered into task submissions before effects, reachability or emission.
proc analyzeStmt*(stmt: astStatements.Stmt, locals: var LocalScope,
    functions: FunctionSymbols, classes: NominalSymbols,
    functionResult: FunctionResult, loopDepth: int): hirStatements.HirStmt =
  if not stmt.typedRegionExpansion.isNil:
    if functions.regionDepth.isNil or functions.regionDepth[] != 0:
      failAt(stmt.span, "nested typed block expansion is not supported in this slice")
    if not functions.consumeExpansion():
      failAt(stmt.span, "typed expansion budget exceeded")
    inc functions.regionDepth[]
    defer: dec functions.regionDepth[]
    var provisional = locals.fork()
    let checked = analyzeScopedStatementBlock(stmt.thenBranch, provisional,
      functions, classes, functionResult, loopDepth)
    let facts = typedRegionFacts(checked, functions, stmt.span)
    let replacement = stmt.typedRegionExpansion(stmt.thenBranch, facts, stmt.span)
    if replacement.isNil: failAt(stmt.span, "empty typed block replacement")
    # Analyze the generated ordinary statement against the original scope;
    # neither provisional locals nor its HIR become executable output.
    return analyzeStmt(replacement, locals, functions, classes, functionResult, loopDepth)
  result = analyzeCoreStmt(stmt, locals, functions, classes, functionResult, loopDepth)
  result.flowPolicy = stmt.flowPolicy
  result.flowRegion = stmt.flowRegion
