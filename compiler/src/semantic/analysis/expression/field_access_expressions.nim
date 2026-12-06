## Resolve behavior-qualified members without introducing a runtime subobject.
## The receiver is evaluated/analyzed exactly once; a behavior is a name, not a value.

type MemberReceiver = object
  value: HirExpr
  source: astExpressions.Expr
  ownerName: string
  isStatic: bool
  behaviorName: string

## Checks whether a class declares the named behavior compartment.
proc hasBehavior(owner: ClassSymbol, name: string): bool =
  for behavior in owner.behaviors:
    if behavior.name == name: return true
  false

## Enforces the declaring qualifier and explicit same-class dependency rules.
proc checkBehaviorAccess(owner: ClassSymbol, memberBehavior, qualifier: string,
    span: SourceSpan, locals: LocalScope, interfaceRebinding = false) =
  if memberBehavior.len == 0:
    if qualifier.len > 0:
      failAt(span, "member does not belong to behavior '" & qualifier & "'")
    return
  if not interfaceRebinding:
    if qualifier != memberBehavior:
      failAt(span, "member must be qualified by behavior '" & memberBehavior & "'")
  if locals.behaviorOwner != owner.name or locals.behaviorName.len == 0:
    return
  if locals.behaviorName == memberBehavior: return
  for behavior in owner.behaviors:
    if behavior.name == locals.behaviorName and memberBehavior in behavior.uses:
      return
  failAt(span, "behavior '" & locals.behaviorName & "' requires uses " & memberBehavior)

## Builds the nominal receiver information from a resolved expression.
proc receiverFromValue(source: astExpressions.Expr, value: HirExpr): MemberReceiver =
  result = MemberReceiver(source: source, value: value)
  if value.typ.isDefinedValue:
    result.ownerName = value.typ.valueName
  elif value.typ.kind == etkClass:
    result.ownerName = value.typ.className

## Resolves a field through its behavior-qualified receiver.
proc resolveField(expr: astExpressions.Expr, receiver: MemberReceiver,
    locals: LocalScope, classes: NominalSymbols): HirExpr =
  if receiver.isStatic:
    let owner = classes.getClass(receiver.ownerName)
    for field in owner.classFields:
      if field.name == expr.fieldName:
        checkBehaviorAccess(owner, field.behaviorName, receiver.behaviorName,
          expr.span, locals)
        return HirExpr(kind: hekClassFieldAccess, span: expr.span, typ: field.typ,
          classFieldOwner: owner.typ, classFieldName: field.name)
    failAt(expr.span, "class '" & owner.name & "' has no class-owned field '" &
      expr.fieldName & "'")

  let target = receiver.value
  if target.typ.isOptional:
    failAt(expr.target.span, "optional value '" & optionalPathKey(expr.target) &
      "' requires an exists block before member access")

  let composite = target.typ.isDefinedValue and target.typ.representation.kind == vrComposite
  if target.typ.kind != etkClass and not composite:
    failAt(expr.span, "field access requires a class value but got " & target.typ.displayName)
  if not classes.containsClass(receiver.ownerName):
    failAt(expr.span, "unknown class type '" & receiver.ownerName & "'")
  let owner = classes.getClass(receiver.ownerName)
  for field in owner.fields:
    if field.name == expr.fieldName:
      checkBehaviorAccess(owner, field.behaviorName, receiver.behaviorName,
        expr.span, locals)
      let raw = HirExpr(kind: hekFieldAccess, span: expr.span, typ: field.typ,
        target: target, sourceFieldName: field.name)
      if field.typ.isOptional and locals.isOptionalProven(optionalPathKey(expr)):
        return HirExpr(kind: hekOptionalGet, span: expr.span,
          typ: requiredType(field.typ), optionalValue: raw)
      return raw
  failAt(expr.span, "class '" & owner.name & "' has no field '" & expr.fieldName & "'")

## Separates the behavior qualifier from the actual receiver without creating a runtime value.
proc resolveMemberReceiver(source: astExpressions.Expr, locals: LocalScope,
    functions: FunctionSymbols, classes: NominalSymbols): MemberReceiver =
  if source.kind == astExpressions.ekIdentifier and
      not locals.contains(source.name) and classes.containsClass(source.name):
    return MemberReceiver(source: source, ownerName: source.name, isStatic: true)
  if source.kind == astExpressions.ekFieldAccess:
    var parent = resolveMemberReceiver(source.target, locals, functions, classes)
    if parent.behaviorName.len == 0 and parent.ownerName.len > 0 and
        classes.containsClass(parent.ownerName) and
        (parent.isStatic or not parent.value.typ.isOptional) and
        hasBehavior(classes.getClass(parent.ownerName), source.fieldName):
      parent.behaviorName = source.fieldName
      return parent
    return receiverFromValue(source, resolveField(source, parent, locals, classes))
  receiverFromValue(source, analyzeExpr(source, locals, functions, classes))

## Resolves one field expression through the common member receiver rules.
proc analyzeFieldAccess(expr: astExpressions.Expr, locals: LocalScope,
    functions: FunctionSymbols, classes: NominalSymbols): HirExpr =
  resolveField(expr, resolveMemberReceiver(expr.target, locals, functions, classes),
    locals, classes)
