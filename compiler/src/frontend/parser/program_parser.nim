## Parses top-level class and function declarations into one program AST.

import ../../diagnostics/errors
import ../lexer/token
import ../ast/program
import core
import ../grammar/operators
import ../expansion/untyped
import statement_parser
import ../ast/statements
import ../../source/span
import expression_parser
import source_structure
import declaration_parser
import import_parser

## Match a declaration form without executing its transformer.
proc parsePendingDeclaration(parser: var Parser, pending: var PendingDeclaration): bool =
  let start = parser.peek.span
  var selected = parser
  for rule in parser.operators.registeredDeclarationProductions():
    if not parser.startsPattern(rule.pattern): continue
    var candidate = parser
    inc candidate.grammarDepth
    var captures: seq[GrammarCapture]
    if not candidate.matchPattern(rule.pattern, captures, captureBlock): continue
    if result: failAt(start, "ambiguous declaration productions", GrammarErrorCode)
    dec candidate.grammarDepth
    pending = PendingDeclaration(span: coverSpan(start, candidate.previous.span),
      identity: rule.identity, captures: captures)
    selected = candidate
    result = true
  if result:
    var core = parser
    core.operators = nil
    inc core.grammarDepth
    var matched = false
    try:
      discard core.parseCallStmt()
      matched = true
    except CompilerError as error:
      if error.diagnostic.code == GrammarErrorCode: raise
    if matched and core.position() >= selected.position():
      failAt(start, "extension conflicts with a core top-level call", GrammarErrorCode)
    parser = selected

## Parses all supported top-level declarations.
proc parseProgramSyntax*(tokens: seq[Token], operators: OperatorRegistry = nil): Program =
  var parser = initParser(tokens, operators)

  result.imports = parser.parseImports()

  while not parser.check(tkEof):
    var pending: PendingDeclaration
    if parser.parsePendingDeclaration(pending):
      result.pendingDeclarations.add pending
    elif parser.check(tkImport):
      failAt(parser.peek.span, "imports must precede all top-level declarations")
    elif parser.check(tkInterface):
      result.interfaces.add parser.parseInterface()
    elif parser.check(tkClass):
      result.classes.add parser.parseClass()
    elif parser.check(tkLayout):
      result.layouts.add parser.parseLayout()
    elif parser.check(tkNative):
      result.functions.add parser.parseNativeFunction()
    elif parser.check(tkFunction):
      result.functions.add parser.parseFunction()
    elif parser.check(tkIdentifier):
      let statement = parser.parseCallStmt()
      result.layoutConfigCalls.add LayoutConfigCall(
        span: statement.span,
        call: statement.call
      )
    else:
      failAt(
        parser.peek.span,
        "expected top-level interface, class, layout, function, or native function declaration"
      )

  if result.pendingDeclarations.len == 0 and result.interfaces.len == 0 and result.classes.len == 0 and result.layouts.len == 0 and result.layoutConfigCalls.len == 0 and result.functions.len == 0:
    failAt(parser.peek.span, "expected at least one declaration")

## Parse then lower the committed syntax tree, never speculative alternatives.
proc parseProgram*(tokens: seq[Token], operators: OperatorRegistry = nil): Program =
  result = parseProgramSyntax(tokens, operators)
  result.expandProgram(operators)
  if not operators.isNil: validateSourceStructure(result)
