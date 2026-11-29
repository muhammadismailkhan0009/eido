## Resolves function-call expressions and their argument/result contracts.
## Example: `mix(true, 2.5)` resolves a FunctionId and checks both arguments.

## Check an invocation of a structural callable, preserving evaluation order
## by passing the selector as the first argument to the ordinary HIR dispatcher.
proc analyzeIndirectCall(selector: HirExpr, sourceArgs: seq[astExpressions.Expr],
    span: SourceSpan, locals: LocalScope, functions: FunctionSymbols, classes: NominalSymbols): HirCall =
  if selector.typ.kind != etkFunction or selector.typ.isOptional:
    failAt(span, "indirect call requires a definitely-present function reference")
  let signature = selector.typ
  if sourceArgs.len != signature.callableArity:
    failAt(span, "function reference expects " & $signature.callableArity & " arguments")
  var arguments = @[selector]
  for i, argument in sourceArgs:
    arguments.add analyzeExprExpected(argument, signature.callableTypes[i], locals, functions, classes)
  let target = functions.dispatcher(signature, span)
  HirCall(span: span, functionId: target.functionId, functionName: target.sourceName,
    arguments: arguments, result: target.result)

## Resolves one AST call and all of its arguments.
## Example: arguments are analyzed against the target function's parameter types.
proc analyzeCall*(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirCall =
  if expr.kind != astExpressions.ekCall:
    failAt(expr.span, "expected function call")

  if expr.definitionModule.len == 0 and locals.contains(expr.callee):
    let selector = analyzeIdentifier(Expr(kind: ekIdentifier, span: expr.span, name: expr.callee), locals)
    return analyzeIndirectCall(selector, expr.arguments, expr.span, locals, functions, classes)

  if not functions.contains(expr.callee):
    failAt(expr.span, "unknown function '" & expr.callee & "'")

  let target = functions.get(expr.callee)
  if expr.definitionModule.len > 0:
    if target.isNative:
      failAt(expr.span, "definition-site calls cannot introduce native functions")
    for typ in target.parameterTypes:
      if typ.kind notin {etkPrimitive, etkString}:
        failAt(expr.span, "definition-site calls currently require scalar signatures")
    if target.result.kind == frSingle and target.result.typ.kind notin {etkPrimitive, etkString}:
      failAt(expr.span, "definition-site calls currently require scalar signatures")
  if expr.arguments.len != target.parameterTypes.len:
    failAt(
      expr.span,
      "function '" & expr.callee & "' expects " &
        $target.parameterTypes.len & " arguments but got " &
        $expr.arguments.len
    )

  var arguments: seq[HirExpr]
  for index, argument in expr.arguments:
    arguments.add analyzeExprExpected(
      argument,
      target.parameterTypes[index],
      locals,
      functions,
      classes
    )

  HirCall(
    span: expr.span,
    functionId: target.id,
    functionName: target.name,
    isNative: target.isNative,
    arguments: arguments,
    result: target.result
  )

## Resolves a call used as a value and rejects zero-result functions.
## Example: `value()` becomes an HIR expression, while `ping()` cannot initialize a value.
proc analyzeValueCall(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirExpr =
  let call = analyzeCall(expr, locals, functions, classes)
  if call.result.kind == frNone:
    failAt(
      expr.span,
      "function '" & call.functionName & "' does not return a value"
    )

  HirExpr(
    kind: hekCall,
    span: expr.span,
    typ: call.result.typ,
    call: call
  )
