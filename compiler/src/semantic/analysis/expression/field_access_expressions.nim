## Resolves class field access against nominal class schemas.
## Optional receivers require an enclosing exists proof before member access.

## Analyzes one field-access expression and returns the declared or proven field type.
## Example: employee.address is Address? normally and Address inside its exists block.
proc analyzeFieldAccess(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirExpr =
  if expr.target.kind == astExpressions.ekIdentifier and
      not locals.contains(expr.target.name) and
      classes.containsClass(expr.target.name):
    let owner = classes.getClass(expr.target.name)
    for field in owner.classFields:
      if field.name == expr.fieldName:
        return HirExpr(
          kind: hekClassFieldAccess,
          span: expr.span,
          typ: field.typ,
          classFieldOwner: owner.typ,
          classFieldName: field.name
        )
    failAt(
      expr.span,
      "class '" & owner.name & "' has no class-owned field '" &
        expr.fieldName & "'"
    )

  let target = analyzeExpr(expr.target, locals, functions, classes)

  if target.typ.isOptional:
    failAt(
      expr.target.span,
      "optional value '" & optionalPathKey(expr.target) &
        "' requires an exists block before member access"
    )

  let composite = target.typ.isDefinedValue and target.typ.representation.kind == vrComposite
  if target.typ.kind != etkClass and not composite:
    failAt(
      expr.span,
      "field access requires a class value but got " &
        target.typ.displayName
    )

  let targetName = if composite: target.typ.valueName else: target.typ.className
  if not classes.containsClass(targetName):
    failAt(
      expr.span,
      "unknown class type '" & targetName & "'"
    )

  let classSymbol = classes.getClass(targetName)
  for field in classSymbol.fields:
    if field.name == expr.fieldName:
      let raw = HirExpr(
        kind: hekFieldAccess,
        span: expr.span,
        typ: field.typ,
        target: target,
        sourceFieldName: field.name
      )

      if field.typ.isOptional and
          locals.isOptionalProven(optionalPathKey(expr)):
        return HirExpr(
          kind: hekOptionalGet,
          span: expr.span,
          typ: requiredType(field.typ),
          optionalValue: raw
        )

      return raw

  failAt(
    expr.span,
    "class '" & classSymbol.name & "' has no field '" &
      expr.fieldName & "'"
  )
