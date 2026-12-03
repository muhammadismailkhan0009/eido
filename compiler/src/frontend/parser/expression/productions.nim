## Bounded declarative pattern matching. Speculative branches only build
## syntax; transformations run after the complete source has parsed.

type BlockCaptureParser* = proc(parser: var Parser): seq[Stmt] {.nimcall.}

## Determine whether the literal anchor can start at the current cursor.
proc startsPattern*(parser: Parser, pattern: GrammarPattern): bool =
  parser.spendGrammar()
  case pattern.kind
  of gpLiteral: parser.matchOperator(pattern.text) > 0
  of gpCategory: parser.startsPattern(parser.operators.categoryPattern(pattern.text))
  of gpSequence: parser.startsPattern(pattern.children[0])
  of gpChoice:
    for child in pattern.children:
      if parser.startsPattern(child): return true
    false
  else: false

## Match one pattern transactionally, with captures committed only on success.
proc matchPattern*(parser: var Parser, pattern: GrammarPattern,
    captures: var seq[GrammarCapture], blockParser: BlockCaptureParser): bool

## Match a pattern while allowing a failed alternative to leave no side effects.
proc matchPatternImpl(parser: var Parser, pattern: GrammarPattern,
    captures: var seq[GrammarCapture], blockParser: BlockCaptureParser): bool =
  parser.spendGrammar()
  case pattern.kind
  of gpLiteral:
    let count = parser.matchOperator(pattern.text)
    if count == 0: return false
    discard parser.consumeOperator(count)
  of gpIdentifier:
    if not parser.check(tkIdentifier): return false
    let token = parser.advance()
    captures.add GrammarCapture(name: pattern.text, isBlock: false,
      value: Expr(kind: ekIdentifier, span: token.span, name: token.lexeme))
  of gpExpression:
    try:
      captures.add GrammarCapture(name: pattern.text, isBlock: false, value: parser.parseExpression())
    except CompilerError as error:
      if error.diagnostic.code == GrammarErrorCode: raise
      return false
  of gpType:
    try:
      captures.add GrammarCapture(name: pattern.text, isType: true,
        capturedType: typeRefParser.parseDeclaredTypeRef(parser))
    except CompilerError as error:
      if error.diagnostic.code == GrammarErrorCode: raise
      return false
  of gpBlock:
    if blockParser.isNil or not parser.check(tkLBrace): return false
    try:
      let previousRegions = parser.activeRegions
      if pattern.region.len > 0:
        parser.activeRegions = previousRegions & @[pattern.region]
      defer: parser.activeRegions = previousRegions
      captures.add GrammarCapture(name: pattern.text, isBlock: true, body: blockParser(parser))
    except CompilerError as error:
      if error.diagnostic.code == GrammarErrorCode: raise
      return false
  of gpCategory:
    return parser.matchPattern(parser.operators.categoryPattern(pattern.text), captures, blockParser)
  of gpSequence:
    for child in pattern.children:
      if not parser.matchPattern(child, captures, blockParser): return false
  of gpChoice:
    var winner = parser
    var found = false
    var selected: seq[GrammarCapture]
    for child in pattern.children:
      var candidate = parser
      var values: seq[GrammarCapture]
      if candidate.matchPattern(child, values, blockParser):
        if found:
          failAt(parser.peek.span, "ambiguous grammar alternatives", GrammarErrorCode)
        winner = candidate
        selected = values
        found = true
    if not found: return false
    parser = winner
    captures.add selected
  of gpOptional:
    discard parser.matchPattern(pattern.children[0], captures, blockParser)
  of gpRepeat:
    while parser.matchPattern(pattern.children[0], captures, blockParser): discard
  of gpSeparated:
    if not parser.matchPattern(pattern.children[0], captures, blockParser): return false
    while true:
      var candidate = parser
      var ignored: seq[GrammarCapture]
      if not candidate.matchPattern(pattern.children[1], ignored, blockParser): break
      if not candidate.matchPattern(pattern.children[0], ignored, blockParser): return false
      parser = candidate
      captures.add ignored
  of gpLookahead:
    var candidate = parser
    var ignored: seq[GrammarCapture]
    return candidate.matchPattern(pattern.children[0], ignored, blockParser)
  true

## Roll back cursor and captures on an unsuccessful match.
proc matchPattern*(parser: var Parser, pattern: GrammarPattern,
    captures: var seq[GrammarCapture], blockParser: BlockCaptureParser): bool =
  var candidate = parser
  var values: seq[GrammarCapture]
  if not candidate.matchPatternImpl(pattern, values, blockParser): return false
  parser = candidate
  captures.add values
  true

## Bind a library-declared lexical scope after the grammar has matched.
## Binder captures must be identifiers; values and the body remain ASTs.
proc scopedExpression(rule: ProductionRule, captures: seq[GrammarCapture],
    span: SourceSpan): ScopedExpression =
  result.enabled = true
  result.bodyIndex = -1
  for i, capture in captures:
    if capture.name == rule.parameterCapture or capture.name == rule.bindingCapture:
      if capture.value.isNil or capture.value.kind != ekIdentifier:
        failAt(span, "scoped production binder must be an identifier", GrammarErrorCode)
      let name = capture.value.name
      if name in result.parameters or name in result.captureNames:
        failAt(span, "duplicate scoped binding: " & name, GrammarErrorCode)
      if capture.name == rule.parameterCapture: result.parameters.add name
      else: result.captureNames.add name
    elif capture.name == rule.valueCapture:
      result.valueIndices.add i
    elif capture.name == rule.bodyCapture:
      if result.bodyIndex >= 0: failAt(span, "scoped production requires one body", GrammarErrorCode)
      result.bodyIndex = i
    else: failAt(span, "unknown scoped production capture", GrammarErrorCode)
  if result.bodyIndex < 0 or result.captureNames.len != result.valueIndices.len:
    failAt(span, "scoped production requires a body and paired capture names/values", GrammarErrorCode)

## Recognize an extension atom or the unchanged core primary. Competing
## extension matches at the same position are rejected, not ordered.
proc parseExtendedPrimary(parser: var Parser): Expr =
  let rules = parser.operators.registeredProductions()
  if rules.len == 0: return parser.parsePrimary()
  if parser.grammarDepth >= 128:
    failAt(parser.peek.span, "grammar nesting limit exceeded", GrammarErrorCode)
  let start = parser.peek.span
  var selected = parser
  var found = false
  for rule in rules:
    if rule.region.len > 0 and rule.region notin parser.activeRegions: continue
    if not parser.startsPattern(rule.pattern): continue
    var candidate = parser
    inc candidate.grammarDepth
    var captures: seq[GrammarCapture]
    if not candidate.matchPattern(rule.pattern, captures, nil): continue
    if found:
      failAt(start, "ambiguous expression productions: " & result.extensionIdentity & " and " & rule.identity, GrammarErrorCode)
    dec candidate.grammarDepth
    result = Expr(kind: ekExtension, span: coverSpan(start, candidate.previous.span),
      extensionIdentity: rule.identity)
    for capture in captures:
      result.extensionCaptures.add capture.name
      result.extensionOperands.add capture.value
    if rule.scoped: result.extensionScope = scopedExpression(rule, captures, start)
    selected = candidate
    found = true
  if not found: return parser.parsePrimary()
  # Core syntax wins on exact consumption; reject instead of changing its
  # meaning. Longer anchored forms (e.g. a contextual word plus a block)
  # may extend a shorter core atom. No worker runs during these trials.
  var core = parser
  core.operators = nil
  inc core.grammarDepth
  var coreMatched = false
  try:
    discard core.parseExpression()
    coreMatched = true
  except CompilerError as error:
    if error.diagnostic.code == GrammarErrorCode: raise
  if coreMatched and core.position() >= selected.position():
    failAt(start, "extension conflicts with a core expression", GrammarErrorCode)
  parser = selected
  result = parser.parseFieldAccessChain(result)
