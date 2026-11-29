## Parses recursive declared type references such as Int, Box<User>, and Pair<String, Int>.

import ../../source/span
import ../../diagnostics/errors
import ../lexer/token
import ../ast/type_references
import core
import ../grammar/operators

## Parses one recursively nested declared type reference.
## Example: Result<List<User>, Error> produces a Result ref containing two type arguments.
proc parseDeclaredTypeRef*(parser: var Parser): TypeRef

## Parse core type grammar; nested arguments still admit registered forms.
proc parseCoreTypeRef(parser: var Parser): TypeRef =
  if parser.check(tkLParen) and parser.checkNext(tkFunction):
    let start = parser.advance()
    result = parser.parseDeclaredTypeRef()
    let close = parser.consume(tkRParen, "expected ')' after function type")
    result.span = coverSpan(start.span, close.span)
    if parser.check(tkQuestion):
      result.span = coverSpan(start.span, parser.advance().span)
      result.isOptional = true
    return
  if parser.check(tkFunction):
    let start = parser.advance()
    discard parser.consume(tkLParen, "expected '(' in function type")
    var arguments: seq[TypeRef]
    if not parser.check(tkRParen):
      while true:
        arguments.add parser.parseDeclaredTypeRef()
        if not parser.check(tkComma): break
        discard parser.advance()
    let close = parser.consume(tkRParen, "expected ')' in function type")
    result = TypeRef(span: coverSpan(start.span, close.span), name: FunctionTypeName,
      arguments: arguments)
    if parser.check(tkReturns):
      discard parser.advance()
      let output = parser.parseDeclaredTypeRef()
      result.name = ReturningFunctionTypeName
      result.arguments.add output
      result.span = coverSpan(start.span, output.span)
    return

  if not (
    parser.check(tkPrimitiveType) or
    parser.check(tkStringType) or
    parser.check(tkIdentifier)
  ):
    failAt(parser.peek.span, "expected declared type")

  let typeToken = parser.advance()
  if typeToken.lexeme in ["Long", "Double"]:
    failAt(typeToken.span, "removed numeric type '" & typeToken.lexeme & "'")

  var typeName = typeToken.lexeme
  var endSpan = typeToken.span

  # Module qualification is legal only for identifier-based nominal types.
  if typeToken.kind == tkIdentifier:
    while parser.check(tkDot):
      var candidate = parser
      discard candidate.advance()
      if not candidate.check(tkIdentifier):
        break

      discard parser.advance()
      let segment = parser.advance()
      typeName.add "." & segment.lexeme
      endSpan = segment.span

  var arguments: seq[TypeRef]

  if parser.check(tkLess):
    discard parser.advance()
    if parser.check(tkGreater):
      failAt(parser.peek.span, "generic type arguments cannot be empty")

    while true:
      arguments.add parser.parseDeclaredTypeRef()
      if parser.check(tkComma):
        discard parser.advance()
        continue

      let close = parser.consume(
        tkGreater,
        "expected '>' after generic type arguments"
      )
      endSpan = close.span
      break

  var isOptional = false
  if parser.check(tkQuestion):
    let question = parser.advance()
    endSpan = question.span
    isOptional = true

  TypeRef(
    span: coverSpan(typeToken.span, endSpan),
    name: typeName,
    arguments: arguments,
    isOptional: isOptional
  )

type TypeCapture = tuple[name: string, typ: TypeRef]

## Match a type-only pattern transactionally, preserving the shared budget.
proc matchTypePattern(parser: var Parser, pattern: GrammarPattern,
    captures: var seq[TypeCapture]): bool

## Match validated declarative type grammar without running worker code.
proc matchTypePatternImpl(parser: var Parser, pattern: GrammarPattern,
    captures: var seq[TypeCapture]): bool =
  parser.spendGrammar()
  case pattern.kind
  of gpLiteral:
    let count = parser.matchOperator(pattern.text)
    if count == 0: return false
    discard parser.consumeOperator(count)
  of gpType:
    try:
      captures.add (pattern.text, parser.parseDeclaredTypeRef())
    except CompilerError as error:
      if error.diagnostic.code == GrammarErrorCode: raise
      return false
  of gpCategory:
    return parser.matchTypePattern(parser.operators.categoryPattern(pattern.text), captures)
  of gpSequence:
    for child in pattern.children:
      if not parser.matchTypePattern(child, captures): return false
  of gpChoice:
    var found = false
    var selected = parser
    var values: seq[TypeCapture]
    for child in pattern.children:
      var candidate = parser
      var items: seq[TypeCapture]
      if candidate.matchTypePattern(child, items):
        if found: failAt(parser.peek.span, "ambiguous type grammar alternatives", GrammarErrorCode)
        found = true
        selected = candidate
        values = items
    if not found: return false
    parser = selected
    captures.add values
  of gpOptional: discard parser.matchTypePattern(pattern.children[0], captures)
  of gpRepeat:
    while parser.matchTypePattern(pattern.children[0], captures): discard
  of gpSeparated:
    if not parser.matchTypePattern(pattern.children[0], captures): return false
    while true:
      var candidate = parser
      var items: seq[TypeCapture]
      if not candidate.matchTypePattern(pattern.children[1], items): break
      if not candidate.matchTypePattern(pattern.children[0], items): return false
      parser = candidate
      captures.add items
  of gpLookahead:
    var candidate = parser
    var ignored: seq[TypeCapture]
    return candidate.matchTypePattern(pattern.children[0], ignored)
  else: failAt(parser.peek.span, "invalid capture in type production", GrammarErrorCode)
  true

## Commit only successful type matches.
proc matchTypePattern(parser: var Parser, pattern: GrammarPattern,
    captures: var seq[TypeCapture]): bool =
  var candidate = parser
  var items: seq[TypeCapture]
  if not candidate.matchTypePatternImpl(pattern, items): return false
  parser = candidate
  captures.add items
  true

## Parse a pending type extension or an ordinary core type.
proc parseDeclaredTypeRef*(parser: var Parser): TypeRef =
  let rules = parser.operators.registeredTypeProductions()
  if rules.len == 0: return parser.parseCoreTypeRef()
  if parser.grammarDepth >= 128: failAt(parser.peek.span, "type grammar nesting limit exceeded", GrammarErrorCode)
  var selected = parser
  var found = false
  let start = parser.peek.span
  for rule in rules:
    var candidate = parser
    inc candidate.grammarDepth
    var captures: seq[TypeCapture]
    if not candidate.matchTypePattern(rule.pattern, captures): continue
    if found: failAt(start, "ambiguous type productions", GrammarErrorCode)
    found = true
    dec candidate.grammarDepth
    selected = candidate
    result = TypeRef(span: coverSpan(start, candidate.previous.span), name: "@typeExtension",
      extensionIdentity: rule.identity)
    for item in captures:
      result.arguments.add item.typ
      result.extensionCaptures.add item.name
  if not found: return parser.parseCoreTypeRef()
  var core = parser
  core.operators = nil
  inc core.grammarDepth
  var coreMatched = false
  try:
    discard core.parseCoreTypeRef()
    coreMatched = true
  except CompilerError as error:
    if error.diagnostic.code == GrammarErrorCode: raise
  if coreMatched and core.position() >= selected.position():
    failAt(start, "extension conflicts with a core type", GrammarErrorCode)
  parser = selected
  if parser.check(tkQuestion):
    result.isOptional = true
    result.span = coverSpan(start, parser.advance().span)
