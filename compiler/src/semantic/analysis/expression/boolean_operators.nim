## Analyzes Boolean word negation and lowers it to typed HIR.
## Example: `not active` requires Bool and produces Bool HIR.
proc analyzeBooleanNot(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirExpr =
  let operand = analyzeExpr(expr.operand, locals, functions, classes)
  let custom = customValueOperator(expr, "not", @[operand], classes)
  if not custom.isNil: return custom
  if operand.typ != etBool and not (operand.typ.isDefinedBoolean and not operand.typ.isOptional):
    failAt(
      expr.span,
      "'not' requires Bool but got " & operand.typ.displayName
    )

  HirExpr(
    kind: hekUnary,
    span: expr.span,
    typ: operand.typ,
    unaryOp: huoNot,
    operand: operand
  )

## Analyzes short-circuit Boolean binary operators and lowers them to typed HIR.
## Example: `ready and valid` requires two Bool operands and produces Bool HIR.
proc analyzeBooleanBinary(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirExpr =
  let left = analyzeExpr(expr.left, locals, functions, classes)
  let right = analyzeExpr(expr.right, locals, functions, classes)

  if left.typ != right.typ or (left.typ != etBool and
      not (left.typ.isDefinedBoolean and not left.typ.isOptional)):
    failAt(
      expr.span,
      "'and' and 'or' require Bool operands"
    )

  let op =
    if expr.op == astExpressions.boAnd: hboAnd else: hboOr

  HirExpr(
    kind: hekBinary,
    span: expr.span,
    typ: left.typ,
    op: op,
    left: left,
    right: right
  )
