## Registry-aware precedence climbing (Pratt-style). Core prefix and infix
## bindings preserve the previous recursive-descent grammar.

## Find the longest matching enabled extension in the current fixity position.
proc findOperator(parser: Parser, prefix: bool): tuple[rule: OperatorRule, count: int] =
  for rule in parser.operators.registeredOperators():
    if (rule.fixity == fxPrefix) != prefix: continue
    if rule.spelling[0] in {'a'..'z', 'A'..'Z', '_'} and
        parser.peek.kind != tkIdentifier: continue
    let count = parser.matchOperator(rule.spelling)
    if count > result.count:
      result = (rule, count)
    elif count > 0 and count == result.count:
      failAt(parser.peek.span, "ambiguous operator: " & rule.spelling, GrammarErrorCode)

## Compare an incoming operator against the enclosing binding boundary.
proc binds(parser: Parser, group, boundary: string, equal: bool): bool =
  if boundary.len == 0: return true
  case parser.operators.relation(group, boundary)
  of prStronger: true
  of prWeaker: false
  of prEqual: equal
  of prUnrelated:
    failAt(parser.peek.span, "incomparable operator precedence; add parentheses", GrammarErrorCode)

## Forward declaration for recursive prefix/infix parsing.
proc parseBinding(parser: var Parser, boundary: string, equal: bool): Expr

## Parse a core or extension prefix, preserving the old not/minus restrictions.
proc parsePrefix(parser: var Parser, boundary: string): Expr =
  let custom = parser.findOperator(true)
  if custom.count > 0:
    if not parser.binds(custom.rule.group, boundary, true):
      failAt(parser.peek.span, "prefix operator requires parentheses here")
    let token = parser.consumeOperator(custom.count)
    let operand = parser.parseBinding(custom.rule.group, true)
    return Expr(kind: ekExtension, span: coverSpan(token.span, operand.span),
      extensionIdentity: custom.rule.identity, extensionOperands: @[operand])
  if parser.check(tkNot) or parser.check(tkMinus):
    let group = if parser.check(tkNot): "not" else: "negation"
    if not parser.binds(group, boundary, true):
      failAt(parser.peek.span, "prefix operator requires parentheses here")
    let token = parser.advance()
    let operand = parser.parseBinding(group, true)
    return Expr(kind: ekUnary, span: coverSpan(token.span, operand.span),
      unaryOp: if token.kind == tkNot: uoNot else: uoNegate, operand: operand)
  parser.parseExtendedPrimary()

## Parse operators according to a partial order, not an arbitrary numeric rank.
proc parseBinding(parser: var Parser, boundary: string, equal: bool): Expr =
  inc parser.bindingDepth
  defer: dec parser.bindingDepth
  if not parser.operators.isNil and parser.bindingDepth > 512:
    failAt(parser.peek.span, "extended expression nesting limit exceeded", GrammarErrorCode)
  result = parser.parsePrefix(boundary)
  var lastNonAssociative = ""
  while true:
    let custom = parser.findOperator(false)
    let core = coreInfix(parser.peek)
    if custom.count == 0 and not core.found: break
    let group = if custom.count > 0: custom.rule.group else: core.group
    if not parser.binds(group, boundary, equal): break
    if group == lastNonAssociative:
      failAt(parser.peek.span, "non-associative operators require parentheses", GrammarErrorCode)
    if custom.count > 0:
      let rule = custom.rule
      let token = parser.consumeOperator(custom.count)
      if rule.fixity == fxPostfix:
        result = Expr(kind: ekExtension, span: coverSpan(result.span, token.span),
          extensionIdentity: rule.identity, extensionOperands: @[result])
      else:
        let right = parser.parseBinding(group, rule.associativity == assocRight)
        result = Expr(kind: ekExtension, span: binarySpan(result, right),
          extensionIdentity: rule.identity, extensionOperands: @[result, right])
        if rule.associativity == assocNone: lastNonAssociative = group
    else:
      discard parser.advance()
      let right = parser.parseBinding(group, false)
      result = Expr(kind: ekBinary, span: binarySpan(result, right),
        op: core.op, left: result, right: right)
