## Provides token-cursor mechanics shared by all parser modules. Example: `consume(tkSemicolon, ...)` requires the next token to be `;`.

import ../../diagnostics/errors
import ../lexer/token
import ../grammar/operators

const GrammarErrorCode* = "EIDO1100"

type
  Parser* = object
    tokens: seq[Token]
    current: int
    operators*: OperatorRegistry
    grammarBudget*: ref int
    grammarDepth*: int
    bindingDepth*: int

## Creates a parser positioned at the first token. Example: the token list for `function main...` starts with current index 0.
proc initParser*(tokens: seq[Token], operators: OperatorRegistry = nil): Parser =
  discard operators.registeredOperators()
  result = Parser(tokens: tokens, current: 0, operators: operators)
  new(result.grammarBudget)
  result.grammarBudget[] = 1000000

## Returns the next parser token without consuming it. Example: statement parsing checks whether the next token is `tkVar` or `tkReturn`.
proc peek*(parser: Parser): Token =
  parser.tokens[parser.current]

## Returns the token most recently consumed by the parser. Example: after consuming `return`, this returns the `tkReturn` token.
proc previous*(parser: Parser): Token =
  parser.tokens[parser.current - 1]

## Tests the next token kind without consuming it. Example: `check(tkVar)` decides whether the next statement is a variable declaration.
proc check*(parser: Parser, kind: TokenKind): bool =
  parser.peek.kind == kind

## Tests a token one position after the current token. Example: an identifier followed by `(` starts a call statement, while one followed by `=` starts assignment.
proc checkNext*(parser: Parser, kind: TokenKind): bool =
  let index = parser.current + 1
  index < parser.tokens.len and parser.tokens[index].kind == kind

## Spend the shared source exploration budget, including speculative token work.
proc spendGrammar*(parser: Parser) =
  dec parser.grammarBudget[]
  if parser.grammarBudget[] < 0:
    failAt(parser.peek.span, "grammar exploration budget exceeded", GrammarErrorCode)

## Consumes the current parser token and returns it. Example: consuming `tkPlus` moves expression parsing to the right operand.
proc advance*(parser: var Parser): Token =
  if parser.grammarDepth > 0: parser.spendGrammar()
  if not parser.check(tkEof):
    inc parser.current
  parser.previous

## Renders source-equivalent tokens for a compile-time declaration body.
proc position*(parser: Parser): int =
  parser.current

## Reconstructs source-equivalent tokens from a parser interval.
proc tokenSource*(parser: Parser, first, pastLast: int): string =
  for i in first ..< pastLast:
    result.add parser.tokens[i].lexeme & " "

## Requires a specific next token and consumes it, otherwise reports a syntax error. Example: function declarations require `(` after the function name.
proc consume*(
  parser: var Parser,
  kind: TokenKind,
  message: string
): Token =
  if parser.check(kind):
    return parser.advance()
  failAt(parser.peek.span, message)

## Match a contextual literal using contiguous stable tokens, without consuming.
## Identifier literals match one complete word; punctuation may span tokens.
proc matchOperator*(parser: Parser, spelling: string): int =
  var text = ""
  var index = parser.current
  while index < parser.tokens.len and parser.tokens[index].kind != tkEof:
    let token = parser.tokens[index]
    if index > parser.current and
        parser.tokens[index - 1].span.endOffset != token.span.startOffset:
      return 0
    text.add token.lexeme
    if text == spelling: return index - parser.current + 1
    if text.len >= spelling.len or spelling[0 ..< text.len] != text: return 0
    inc index

## Consume an already matched operator and preserve its complete original span.
proc consumeOperator*(parser: var Parser, count: int): Token =
  result = parser.advance()
  for i in 1 ..< count:
    let next = parser.advance()
    result.lexeme.add next.lexeme
    result.span.endOffset = next.span.endOffset
