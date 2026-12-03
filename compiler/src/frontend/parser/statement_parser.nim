## Parses statement forms such as declarations, assignments, calls, and returns. Example: `notify(10);` becomes an `skCall` statement.

import ../../source/span
import ../../diagnostics/errors
import ../lexer/token
import ../ast/statements
import ../ast/expressions
import core
import ../grammar/operators
import expression_parser

## Parses one statement using the owning statement-family parser.
## Example: declarations, assignments, calls, returns, and conditionals dispatch here.
proc parseStatement*(parser: var Parser): Stmt

## Parses a `var` declaration statement. Example: `var salary = 5000;` becomes `skVar` with initializer `5000`.
proc parseVarStmt*(parser: var Parser): Stmt =
  let start = parser.consume(tkVar, "expected 'var'")
  let name = parser.consume(tkIdentifier, "expected variable name")
  discard parser.consume(tkEqual, "expected '=' after variable name")
  let policy = parser.flowPolicy()
  if policy != 0: discard parser.advance()
  let initializer = parser.parseExpression()
  if policy != 0 and initializer.kind notin {ekCall, ekMethodCall}:
    failAt(initializer.span, "flow submission requires an ordinary function or method call")
  let semicolon = parser.consume(
    tkSemicolon,
    "expected ';' after variable declaration"
  )

  Stmt(
    kind: skVar,
    flowPolicy: policy,
    span: coverSpan(start.span, semicolon.span),
    name: name.lexeme,
    initializer: initializer
  )

## Parses the restricted mutation target forms supported by `set`.
## Example: `value` is a local target while `self.balance` is an own-field target.
proc parseSetTarget(parser: var Parser): Expr =
  if parser.check(tkIdentifier):
    let target = parser.advance()
    let targetExpr = Expr(
      kind: ekIdentifier,
      span: target.span,
      name: target.lexeme
    )
    if parser.check(tkDot):
      discard parser.advance()
      let field = parser.consume(
        tkIdentifier,
        "expected field name after class qualifier"
      )
      return Expr(
        kind: ekFieldAccess,
        span: coverSpan(target.span, field.span),
        target: targetExpr,
        fieldName: field.lexeme
      )
    return targetExpr

  if parser.check(tkSelf):
    let receiver = parser.advance()
    discard parser.consume(tkDot, "expected '.' after 'self' in set target")
    let field = parser.consume(tkIdentifier, "expected field name after 'self.'")
    let selfExpr = Expr(
      kind: ekIdentifier,
      span: receiver.span,
      name: receiver.lexeme
    )
    return Expr(
      kind: ekFieldAccess,
      span: coverSpan(receiver.span, field.span),
      target: selfExpr,
      fieldName: field.lexeme
    )

  failAt(parser.peek.span, "expected local, 'self.<field>', or 'Class.field' after 'set'")

## Parses explicit mutation of an existing binding or own-class field.
## Example: `set salary = 6000;` and `set self.balance = 0;`.
proc parseSetStmt*(parser: var Parser): Stmt =
  let start = parser.consume(tkSet, "expected 'set'")
  let target = parser.parseSetTarget()
  discard parser.consume(tkEqual, "expected '=' after set target")
  let value = parser.parseExpression()
  let semicolon = parser.consume(
    tkSemicolon,
    "expected ';' after set statement"
  )

  Stmt(
    kind: skAssign,
    span: coverSpan(start.span, semicolon.span),
    target: target,
    assignedValue: value
  )

## Parses a standalone function call statement. Example: `notify(10);` becomes `skCall` and may later discard a returned value.
proc parseCallStmt*(parser: var Parser): Stmt =
  let policy = parser.flowPolicy()
  let start = parser.peek.span
  if policy != 0: discard parser.advance()
  let call = parser.parseExpression()
  if policy != 0 and call.kind notin {ekCall, ekMethodCall}:
    failAt(call.span, "flow submission requires an ordinary function or method call")
  if call.kind notin {ekCall, ekMethodCall, ekExtension}:
    failAt(call.span, "only a function or method call may be used as an expression statement")

  let semicolon = parser.consume(
    tkSemicolon,
    "expected ';' after function call"
  )

  Stmt(
    kind: skCall,
    flowPolicy: policy,
    span: coverSpan(start, semicolon.span),
    call: call
  )

## Parses a return statement with zero or one value. Example: `return;` has no value while `return total;` stores `total`.
proc parseReturnStmt*(parser: var Parser): Stmt =
  let start = parser.consume(tkReturn, "expected 'return'")
  var value: Expr = nil
  if not parser.check(tkSemicolon):
    value = parser.parseExpression()

  let semicolon = parser.consume(
    tkSemicolon,
    "expected ';' after return"
  )

  Stmt(
    kind: skReturn,
    span: coverSpan(start.span, semicolon.span),
    value: value
  )

include statement/braced_blocks
include statement/conditional_statements
include statement/while_statements
include statement/for_statements
include statement/loop_control_statements

## Parses one statement by dispatching to its semantic statement family.
## Example: `if (ready) { return; }` and `while (ready) { ... }` delegate to focused parsers.
proc parseCoreStatement(parser: var Parser): Stmt =
  if parser.startsFlowRegion():
    let start = parser.advance()
    var runtime: Expr
    if parser.check(tkLParen):
      discard parser.advance()
      runtime = parser.parseExpression()
      discard parser.consume(tkRParen, "expected ')' after flow runtime")
    inc parser.flowDepth
    let blockResult = parser.parseBracedStatementBlock("flow region")
    dec parser.flowDepth
    return Stmt(kind: skIf, flowRegion: true,
      span: coverSpan(start.span, blockResult.closeBrace.span),
      condition: runtime, thenBranch: blockResult.body)
  if parser.flowPolicy() != 0:
    return parser.parseCallStmt()

  if parser.check(tkVar):
    return parser.parseVarStmt()

  if parser.check(tkReturn):
    return parser.parseReturnStmt()

  if parser.check(tkIf):
    return parser.parseIfStmt()

  if parser.check(tkWhile):
    return parser.parseWhileStmt()

  if parser.check(tkFor):
    return parser.parseForStmt()

  if parser.check(tkBreak):
    return parser.parseBreakStmt()

  if parser.check(tkContinue):
    return parser.parseContinueStmt()

  if parser.check(tkSet):
    return parser.parseSetStmt()

  if parser.check(tkSelf) and parser.checkNext(tkDot):
    return parser.parseCallStmt()

  if parser.check(tkIdentifier) and
      (
        parser.checkNext(tkLParen) or
        parser.checkNext(tkDot) or
        parser.checkNext(tkLess)
      ):
    return parser.parseCallStmt()

  failAt(
    parser.peek.span,
    "expected variable declaration, set statement, function call, return, if, while, for, break, continue, or '}'"
  )

## Capture a complete ordinary/extended braced block without executing macros.
proc captureBlock*(parser: var Parser): seq[Stmt] =
  parser.parseBracedStatementBlock("syntax capture").body

## Recognize a statement production transactionally, then fall back to core.
proc parseStatement*(parser: var Parser): Stmt =
  let rules = parser.operators.registeredStatementProductions()
  if rules.len == 0: return parser.parseCoreStatement()
  if parser.grammarDepth >= 128:
    failAt(parser.peek.span, "grammar nesting limit exceeded", GrammarErrorCode)
  let start = parser.peek.span
  var selected = parser
  for rule in rules:
    if rule.region.len > 0 and rule.region notin parser.activeRegions: continue
    if not parser.startsPattern(rule.pattern): continue
    var candidate = parser
    inc candidate.grammarDepth
    var captures: seq[GrammarCapture]
    if not candidate.matchPattern(rule.pattern, captures, captureBlock): continue
    if not result.isNil:
      failAt(start, "ambiguous statement productions", GrammarErrorCode)
    dec candidate.grammarDepth
    result = Stmt(kind: skExtension, span: coverSpan(start, candidate.previous.span),
      extensionIdentity: rule.identity, extensionCaptures: captures)
    selected = candidate
  if result.isNil: return parser.parseCoreStatement()
  var core = parser
  core.operators = nil
  inc core.grammarDepth
  var matched = false
  try:
    discard core.parseCoreStatement()
    matched = true
  except CompilerError as error:
    if error.diagnostic.code == GrammarErrorCode: raise
  if matched and core.position() >= selected.position():
    failAt(start, "extension conflicts with a core statement", GrammarErrorCode)
  parser = selected
