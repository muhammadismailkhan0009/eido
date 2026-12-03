## Renders resolved field access using generated backend field names.
## Example: employee.address.zip becomes chained generated Nim field access.

## Renders one field-access expression recursively from its receiver.
proc renderFieldAccess(expr: hirExpressions.HirExpr): string =
  classFieldGetName(
    (if expr.target.typ.isDefinedValue: expr.target.typ.valueName else: expr.target.typ.className),
    expr.sourceFieldName
  ) & "(" & renderExpr(expr.target) & ")"
