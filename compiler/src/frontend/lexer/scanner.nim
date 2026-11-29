## Scans raw Eido source into tokens while tracking line and column positions. Example: `return 1.5;` becomes return/Float-literal/semicolon tokens.

import ../../source/[source_unit, span]
import ../../diagnostics/errors
import token
import keywords

type
  Lexer* = object
    source: string
    sourceId: SourceId
    sourcePath: string
    sourceOrigin: SourceOrigin
    embeddedSdk: bool
    current: int
    line: int
    column: int
    extraCharacters: set[char]

## Creates a lexer positioned at the first character of an anonymous in-memory source.
## Example: `initLexer("var x = 5;")` starts at line 1, column 1 with no file path.
proc initLexer*(source: string, extraCharacters: set[char] = {}): Lexer =
  Lexer(
    source: source,
    sourceId: SourceId(-1),
    sourcePath: "",
    sourceOrigin: soOrdinary,
    current: 0,
    line: 1,
    column: 1,
    extraCharacters: extraCharacters
  )

## Creates a lexer for one identified project source unit.
## Example: tokens from `src/main.eido` retain that path in every produced span.
proc initLexer*(sourceUnit: SourceUnit, extraCharacters: set[char] = {}): Lexer =
  Lexer(
    source: sourceUnit.text,
    sourceId: sourceUnit.id,
    sourcePath: sourceUnit.path,
    sourceOrigin: sourceUnit.origin,
    embeddedSdk: sourceUnit.embeddedSdk,
    current: 0,
    line: 1,
    column: 1,
    extraCharacters: extraCharacters
  )

## Raises a lexer diagnostic while retaining the current source-file path.
## Example: an invalid character in src/main.eido is reported with that path.
proc failLexerAt(lexer: Lexer, line, column: int, message: string) {.noreturn.} =
  failAt(lexer.sourcePath, line, column, message)

## Reports whether the lexer consumed all source characters. Example: after scanning the last `;`, the next check eventually becomes true.
proc atEnd(lexer: Lexer): bool =
  lexer.current >= lexer.source.len

## Reads a source character ahead without consuming it. Example: distance 0 reads the current character and distance 1 reads the following character.
proc peekAt(lexer: Lexer, distance: int): char =
  let index = lexer.current + distance
  if index >= lexer.source.len: '\0' else: lexer.source[index]

## Reads the current source character without consuming it. Example: while scanning `var`, it can inspect the next `a` before advancing.
proc peek(lexer: Lexer): char =
  lexer.peekAt(0)

## Checks whether a character may begin an Eido identifier. Example: `a` and `_` are valid starts, while `5` is not.
proc isIdentStart(c: char): bool =
  c in {'a'..'z', 'A'..'Z', '_'}

## Checks whether a character may continue an identifier. Example: `5` is allowed inside `value5` even though it cannot start the name.
proc isIdentPart(c: char): bool =
  isIdentStart(c) or c in {'0'..'9'}

## Checks whether a character is a hexadecimal digit. Example: `F` is valid inside the Char literal `'\u004F'`.
proc isHexDigit(c: char): bool =
  c in {'0'..'9', 'a'..'f', 'A'..'F'}

## Consumes one source character and updates offset/line/column state. Example: consuming `\n` moves the lexer to the next line.
proc advance(lexer: var Lexer): char =
  result = lexer.source[lexer.current]
  inc lexer.current
  if result == '\n':
    inc lexer.line
    lexer.column = 1
  else:
    inc lexer.column

## Conditionally consumes one expected source character.
## Example: after scanning `=`, matching another `=` distinguishes equality from assignment.
proc matchNext(lexer: var Lexer, expected: char): bool =
  if lexer.atEnd or lexer.peek != expected:
    return false
  discard lexer.advance()
  true

## Builds one token with its source span. Example: scanned text `123` becomes a `tkInteger` token pointing back to its exact location.
proc makeToken(
  lexer: Lexer,
  kind: TokenKind,
  lexeme: string,
  startOffset, endOffset, line, column: int
): Token =
  Token(
    kind: kind,
    lexeme: lexeme,
    span: initSourceSpan(
      lexer.sourceId,
      lexer.sourcePath,
      startOffset,
      endOffset,
      line,
      column,
      lexer.sourceOrigin,
      lexer.embeddedSdk
    )
  )

## Consumes lexically insignificant trivia before the next token.
## Whitespace and // line comments are ignored, while a single / remains the division operator.
proc skipTrivia(lexer: var Lexer) =
  while not lexer.atEnd:
    if lexer.peek in {' ', '\t', '\r', '\n'}:
      discard lexer.advance()
    elif lexer.peek == '/' and lexer.peekAt(1) == '/':
      while not lexer.atEnd and lexer.peek notin {'\r', '\n'}:
        discard lexer.advance()
    else:
      break

## Scans an Int or Float literal after its first digit was consumed.
## Example: `2147483648` is still Int and `2.5` is Float; width suffixes are rejected.
proc scanNumber(
  lexer: var Lexer,
  startOffset, startLine, startColumn: int
): Token =
  while not lexer.atEnd and lexer.peek in {'0'..'9'}:
    discard lexer.advance()

  var kind = tkInteger
  if lexer.peek == '.' and lexer.peekAt(1) in {'0'..'9'}:
    kind = tkFloat
    discard lexer.advance()
    while not lexer.atEnd and lexer.peek in {'0'..'9'}:
      discard lexer.advance()

  if lexer.peek in {'L', 'l', 'F', 'f', 'D', 'd'}:
    failLexerAt(lexer,
      startLine,
      startColumn,
      "numeric type suffixes are not supported; use Int or Float directly"
    )

  let text = lexer.source[startOffset ..< lexer.current]
  lexer.makeToken(
    kind, text, startOffset, lexer.current, startLine, startColumn
  )

## Scans one immutable Eido String literal and validates its escapes.
## Example: `"hello\\nworld"` becomes one `tkStringLiteral` token.
proc scanString(
  lexer: var Lexer,
  startOffset, startLine, startColumn: int
): Token =
  while not lexer.atEnd:
    let current = lexer.peek
    if current == '"':
      discard lexer.advance()
      let text = lexer.source[startOffset ..< lexer.current]
      return lexer.makeToken(
        tkStringLiteral, text, startOffset, lexer.current, startLine, startColumn
      )

    if current == '\n' or current == '\r':
      failLexerAt(lexer, startLine, startColumn, "unterminated String literal")

    if current == '\\':
      discard lexer.advance()
      if lexer.atEnd:
        failLexerAt(lexer, startLine, startColumn, "unterminated String escape")
      let escape = lexer.advance()
      if escape notin {'n', 'r', 't', '\\', '"'}:
        failLexerAt(lexer,
          startLine,
          startColumn,
          "unsupported String escape '\\\\" & $escape & "'"
        )
    else:
      discard lexer.advance()

  failLexerAt(lexer, startLine, startColumn, "unterminated String literal")

## Scans one 16-bit Eido Char literal. Example: `'A'`, `'\n'`, and `'\u0041'` each become one `tkChar` token.
proc scanChar(
  lexer: var Lexer,
  startOffset, startLine, startColumn: int
): Token =
  if lexer.atEnd or lexer.peek == '\n' or lexer.peek == '\r':
    failLexerAt(lexer, startLine, startColumn, "unterminated Char literal")

  if lexer.peek == '\'':
    failLexerAt(lexer, startLine, startColumn, "Char literal cannot be empty")

  if lexer.peek == '\\':
    discard lexer.advance()
    if lexer.atEnd:
      failLexerAt(lexer, startLine, startColumn, "unterminated Char escape")

    let escape = lexer.advance()
    case escape
    of 'u':
      for _ in 0 ..< 4:
        if lexer.atEnd or not isHexDigit(lexer.peek):
          failLexerAt(lexer, startLine, startColumn, "Char Unicode escape requires four hexadecimal digits")
        discard lexer.advance()
    of 'n', 'r', 't', 'b', 'f', '\\', '\'':
      discard
    else:
      failLexerAt(lexer, startLine, startColumn, "unsupported Char escape '\\" & $escape & "'")
  else:
    let value = lexer.advance()
    if ord(value) > 127:
      failLexerAt(lexer,
        startLine,
        startColumn,
        "non-ASCII Char literal must use a \\uXXXX escape"
      )

  if lexer.atEnd or lexer.peek != '\'':
    failLexerAt(lexer, startLine, startColumn, "Char literal must contain exactly one character")
  discard lexer.advance()

  let text = lexer.source[startOffset ..< lexer.current]
  lexer.makeToken(
    tkChar, text, startOffset, lexer.current, startLine, startColumn
  )

## Scans and returns the next token from source text. Example: at `+ 5`, the first call returns `tkPlus`.
proc nextToken*(lexer: var Lexer): Token =
  lexer.skipTrivia()

  if lexer.atEnd:
    return lexer.makeToken(
      tkEof, "", lexer.current, lexer.current, lexer.line, lexer.column
    )

  let startOffset = lexer.current
  let startLine = lexer.line
  let startColumn = lexer.column
  let c = lexer.advance()

  if isIdentStart(c):
    while not lexer.atEnd and isIdentPart(lexer.peek):
      discard lexer.advance()
    let text = lexer.source[startOffset ..< lexer.current]
    return lexer.makeToken(
      keywordKind(text), text, startOffset, lexer.current, startLine, startColumn
    )

  if c in {'0'..'9'}:
    return lexer.scanNumber(startOffset, startLine, startColumn)

  if c == '\'':
    return lexer.scanChar(startOffset, startLine, startColumn)

  if c == '"':
    return lexer.scanString(startOffset, startLine, startColumn)

  let kind =
    case c
    of '(': tkLParen
    of ')': tkRParen
    of '[': tkLBracket
    of ']': tkRBracket
    of '{': tkLBrace
    of '}': tkRBrace
    of ';': tkSemicolon
    of ',': tkComma
    of ':': tkColon
    of '.': tkDot
    of '=':
      if lexer.matchNext('='): tkEqualEqual else: tkEqual
    of '!':
      if lexer.matchNext('='):
        tkBangEqual
      else:
        if c in lexer.extraCharacters: tkExtensionSymbol
        else: failLexerAt(lexer, startLine, startColumn, "unexpected character '!'; use '!=' for inequality")
    of '<':
      if lexer.matchNext('='): tkLessEqual else: tkLess
    of '>':
      if lexer.matchNext('='): tkGreaterEqual else: tkGreater
    of '+': tkPlus
    of '-': tkMinus
    of '*': tkStar
    of '/': tkSlash
    of '?': tkQuestion
    else:
      if c in lexer.extraCharacters and c in {'|', '&', '%', '^', '~', '@', '$'}: tkExtensionSymbol
      else: failLexerAt(lexer, startLine, startColumn, "unexpected character '" & $c & "'")

  lexer.makeToken(
    kind,
    lexer.source[startOffset ..< lexer.current],
    startOffset,
    lexer.current,
    startLine,
    startColumn
  )

## Scans the entire source into a token sequence ending in EOF. Example: `return true;` yields return, Bool literal, semicolon, and EOF tokens.
proc lexAll*(source: string, extraCharacters: set[char] = {}): seq[Token] =
  var lexer = initLexer(source, extraCharacters)
  while true:
    let token = lexer.nextToken()
    result.add token
    if token.kind == tkEof:
      break


## Scans an identified project source unit into tokens while preserving source identity.
## Example: every token from `src/main.eido` carries that path in its SourceSpan.
proc lexAll*(sourceUnit: SourceUnit, extraCharacters: set[char] = {}): seq[Token] =
  var lexer = initLexer(sourceUnit, extraCharacters)
  while true:
    let token = lexer.nextToken()
    result.add token
    if token.kind == tkEof:
      break
