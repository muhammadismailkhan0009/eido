import std/[unittest, tables]
import frontend/ast/[expressions, statements, declarations, program]
import frontend/lexer/scanner
import frontend/grammar/operators
import frontend/parser/[program_parser, project_parser]
import frontend/expansion/untyped
import source/[span, source_unit]
import project/model

## Construct a literal pattern over stable lexical tokens.
proc lit(text: string): GrammarPattern =
  GrammarPattern(kind: gpLiteral, text: text)

## Construct a named capture of a core or extended expression.
proc capture(name: string): GrammarPattern =
  GrammarPattern(kind: gpExpression, text: name)

## Create a declarative pattern composition.
proc combine(kind: PatternKind, children: varargs[GrammarPattern]): GrammarPattern =
  GrammarPattern(kind: kind, children: @children)

## Build a structured core call with the captured expression operands.
proc callExpansion(name: string): ProductionExpansion =
  result = proc(operands: seq[Expr], captures: seq[string], span: SourceSpan): Expr =
    Expr(kind: ekCall, callee: name, arguments: operands, span: span)

## Recognize a complete function body with an enabled grammar.
proc parse(text: string, grammar: OperatorRegistry): Expr =
  let source = "function main() returns Int { return " & text & "; }"
  parseProgram(lexAll(source, grammar.extraCharacters()), grammar).functions[0].body[0].value

suite "General expression grammar":
  test "named categories, separated lists, optional clauses and nested extension":
    let grammar = newOperatorRegistry()
    grammar.addCategory("example.items", combine(gpSeparated, capture("item"), lit(",")))
    let pattern = combine(gpSequence, lit("sum"), lit("["),
      GrammarPattern(kind: gpCategory, text: "example.items"), lit("]"),
      combine(gpOptional, combine(gpSequence, lit("plus"), capture("item"))))
    var seen: seq[string]
    grammar.addProduction(ProductionRule(identity: "example.sum", pattern: pattern,
      expand: proc(operands: seq[Expr], names: seq[string], span: SourceSpan): Expr =
        seen = names
        Expr(kind: ekCall, callee: "add", arguments: operands, span: span)))
    grammar.seal()
    let expression = parse("sum [1, sum [2, 3]] plus 4", grammar)
    check expression.callee == "add"
    check expression.arguments.len == 3
    check expression.arguments[1].callee == "add"
    check expression.arguments[1].arguments.len == 2
    check seen == @["item", "item", "item"]
    check parse("sum [5]", grammar).arguments.len == 1
    expect ValueError: discard parse("sum [1,]", grammar)

  test "choice, repetition and lookahead capture only committed values":
    let grammar = newOperatorRegistry()
    grammar.addProduction(ProductionRule(identity: "example.list",
      pattern: combine(gpSequence,
        combine(gpChoice, lit("collect"), lit("gather")), lit("["),
        combine(gpRepeat, combine(gpSequence,
          combine(gpLookahead, capture("discarded")), capture("actual"), lit(";"))),
        lit("]")), expand: callExpansion("list")))
    grammar.seal()
    check parse("collect [1; 2; 3;]", grammar).arguments.len == 3
    check parse("gather []", grammar).arguments.len == 0

  test "grouping and longer shared-prefix productions are disambiguated":
    let grammar = newOperatorRegistry()
    grammar.addProduction(ProductionRule(identity: "example.apply",
      pattern: combine(gpSequence, lit("("), GrammarPattern(kind: gpIdentifier, text: "name"),
        lit(")"), lit("=>"), capture("value")), expand: callExpansion("apply")))
    grammar.seal()
    check parse("(foo) => 7", grammar).callee == "apply"
    check parse("(1 + 2) * 3", grammar).op == boMultiply
    check parse("(foo)", grammar).kind == ekIdentifier

  test "core expressions cannot be replaced by a competing production":
    let grammar = newOperatorRegistry()
    grammar.addProduction(ProductionRule(identity: "example.override",
      pattern: combine(gpSequence, lit("x"), lit("+"), capture("right")),
      expand: callExpansion("override")))
    grammar.seal()
    expect ValueError: discard parse("x + 1", grammar)

  test "competing production matches and alternatives reject ambiguity":
    let grammar = newOperatorRegistry()
    let pattern = combine(gpSequence, lit("word"), lit("["), capture("value"), lit("]"))
    for name in ["example.a", "example.b"]:
      grammar.addProduction(ProductionRule(identity: name,
        pattern: pattern, expand: callExpansion(name)))
    grammar.seal()
    expect ValueError: discard parse("word [1]", grammar)
    let alternative = newOperatorRegistry()
    alternative.addProduction(ProductionRule(identity: "example.ambiguous",
      pattern: combine(gpSequence, lit("word"), combine(gpChoice, lit("["), lit("[")),
        capture("value"), lit("]")), expand: callExpansion("bad")))
    alternative.seal()
    expect ValueError: discard parse("word [1]", alternative)

  test "rejects nullable repeats and recursive categories before parsing":
    let nullable = newOperatorRegistry()
    nullable.addProduction(ProductionRule(identity: "example.bad",
      pattern: combine(gpSequence, lit("word"), combine(gpRepeat, combine(gpOptional, lit("x")))),
      expand: callExpansion("bad")))
    expect ValueError: nullable.seal()
    let recursive = newOperatorRegistry()
    recursive.addCategory("example.loop", GrammarPattern(kind: gpCategory, text: "example.loop"))
    expect ValueError: recursive.seal()
    let unanchored = newOperatorRegistry()
    unanchored.addProduction(ProductionRule(identity: "example.bad",
      pattern: capture("any"), expand: callExpansion("bad")))
    expect ValueError: unanchored.seal()

  test "parsing and speculative alternatives execute no transformers":
    let grammar = newOperatorRegistry()
    var calls = 0
    grammar.addProduction(ProductionRule(identity: "example.word",
      pattern: combine(gpSequence, lit("word"), lit("["), capture("value"), lit("]")),
      expand: proc(operands: seq[Expr], names: seq[string], span: SourceSpan): Expr =
        inc calls
        operands[0]))
    grammar.seal()
    let source = "function main() returns Int { return word [1]; }"
    var raw = parseProgramSyntax(lexAll(source), grammar)
    check calls == 0
    check raw.functions[0].body[0].value.kind == ekExtension
    check raw.functions[0].body[0].value.extensionCaptures == @["value"]
    raw.expandProgram(grammar)
    check calls == 1
    check raw.functions[0].body[0].value.intValue == 1
    expect ValueError:
      discard parseProgram(lexAll(source & " broken"), grammar)
    check calls == 1

  test "whole project syntax is checked before any expansion":
    let grammar = newOperatorRegistry()
    var calls = 0
    grammar.addProduction(ProductionRule(identity: "example.word",
      pattern: combine(gpSequence, lit("word"), lit("["), capture("value"), lit("]")),
      expand: proc(operands: seq[Expr], names: seq[string], span: SourceSpan): Expr =
        inc calls
        operands[0]))
    grammar.seal()
    let project = initProject(ptLibrary, @[
      initSourceUnit(1, "first.eido", "function first() returns Int { return word [1]; }", "a"),
      initSourceUnit(2, "second.eido", "function second( {", "b")])
    expect ValueError:
      discard parseProject(project, {"a": grammar}.toTable)
    check calls == 0

  test "statement production captures a nested block and is not expanded during parsing":
    let grammar = newOperatorRegistry()
    var calls = 0
    grammar.addStatementProduction(StatementProductionRule(identity: "example.block",
      pattern: combine(gpSequence, lit("execute"), GrammarPattern(kind: gpBlock, text: "body")),
      expand: proc(captures: seq[GrammarCapture], span: SourceSpan): Stmt =
        inc calls
        check captures[0].isBlock
        check captures[0].name == "body"
        Stmt(kind: skIf, span: span, condition: Expr(kind: ekBoolean, span: span, boolValue: true),
          thenBranch: captures[0].body)))
    grammar.seal()
    let code = "function main() { execute { execute { var x = 1; } } }"
    var raw = parseProgramSyntax(lexAll(code), grammar)
    check raw.functions[0].body[0].kind == skExtension
    check calls == 0
    raw.expandProgram(grammar)
    check calls == 2
    check raw.functions[0].body[0].kind == skIf
    check raw.functions[0].body[0].thenBranch[0].kind == skIf
    check raw.functions[0].body[0].thenBranch[0].thenBranch[0].kind == skVar

  test "blocks cannot be smuggled into expression productions":
    let grammar = newOperatorRegistry()
    grammar.addCategory("example.block", GrammarPattern(kind: gpBlock, text: "body"))
    grammar.addProduction(ProductionRule(identity: "example.bad",
      pattern: combine(gpSequence, lit("expr"), GrammarPattern(kind: gpCategory, text: "example.block")),
      expand: callExpansion("bad")))
    expect ValueError: grammar.seal()

  test "statement extensions cannot override a complete core statement":
    let grammar = newOperatorRegistry()
    grammar.addStatementProduction(StatementProductionRule(identity: "example.override",
      pattern: combine(gpSequence, lit("return"), capture("value"), lit(";")),
      expand: proc(captures: seq[GrammarCapture], span: SourceSpan): Stmt =
        Stmt(kind: skReturn, span: span, value: captures[0].value)))
    grammar.seal()
    expect ValueError:
      discard parseProgram(lexAll("function main() returns Int { return 1; }"), grammar)

suite "Declaration grammar":
  test "declarations stay pending until the parse has committed":
    let grammar = newOperatorRegistry()
    var calls = 0
    grammar.addDeclarationProduction(DeclarationProductionRule(identity: "example.define",
      pattern: combine(gpSequence, lit("define"), GrammarPattern(kind: gpIdentifier, text: "name"),
        GrammarPattern(kind: gpType, text: "type"), GrammarPattern(kind: gpBlock, text: "body")),
      expand: proc(captures: seq[GrammarCapture], span: SourceSpan): Program =
        inc calls
        check captures[1].isType
        check captures[1].capturedType.name == "Box"
        check captures[1].capturedType.arguments[0].name == "Int"
        check captures[1].capturedType.isOptional
        Program(functions: @[FunctionDecl(span: span, name: captures[0].value.name,
          result: FunctionResultRef(kind: frrSingle, typeRef: captures[1].capturedType),
          body: captures[2].body)])))
    grammar.seal()
    let code = "define build Box<Int>? { return none; }"
    var raw = parseProgramSyntax(lexAll(code), grammar)
    check raw.pendingDeclarations.len == 1
    check raw.functions.len == 0
    check calls == 0
    raw.expandProgram(grammar)
    check calls == 1
    check raw.pendingDeclarations.len == 0
    check raw.functions[0].name == "build"
    check raw.functions[0].result.typeRef.isOptional
    let project = initProject(ptLibrary, @[
      initSourceUnit(1, "first.eido", code, "a"),
      initSourceUnit(2, "second.eido", "function broken( {", "b")])
    expect ValueError: discard parseProject(project, {"a": grammar}.toTable)
    check calls == 1

  test "declaration forms cannot start with a core declaration keyword":
    let grammar = newOperatorRegistry()
    grammar.addDeclarationProduction(DeclarationProductionRule(identity: "example.bad",
      pattern: combine(gpSequence, lit("function"), GrammarPattern(kind: gpIdentifier, text: "name")),
      expand: proc(captures: seq[GrammarCapture], span: SourceSpan): Program = Program()))
    expect ValueError: grammar.seal()

  test "competing declaration forms are rejected before expansion":
    let grammar = newOperatorRegistry()
    let pattern = combine(gpSequence, lit("declare"), GrammarPattern(kind: gpIdentifier, text: "name"), lit(";"))
    var calls = 0
    for name in ["example.a", "example.b"]:
      grammar.addDeclarationProduction(DeclarationProductionRule(identity: name, pattern: pattern,
        expand: proc(captures: seq[GrammarCapture], span: SourceSpan): Program =
          inc calls
          Program()))
    grammar.seal()
    expect ValueError: discard parseProgram(lexAll("declare thing;"), grammar)
    check calls == 0

  test "declaration forms cannot reinterpret a valid top-level call":
    let grammar = newOperatorRegistry()
    grammar.addDeclarationProduction(DeclarationProductionRule(identity: "example.bad",
      pattern: combine(gpSequence, lit("register"), lit("("), lit(")"), lit(";")),
      expand: proc(captures: seq[GrammarCapture], span: SourceSpan): Program = Program()))
    grammar.seal()
    expect ValueError: discard parseProgram(lexAll("register();"), grammar)

  test "type captures cannot leak into expression or statement production":
    let grammar = newOperatorRegistry()
    grammar.addProduction(ProductionRule(identity: "example.bad",
      pattern: combine(gpSequence, lit("word"), GrammarPattern(kind: gpType, text: "type")),
      expand: callExpansion("bad")))
    expect ValueError: grammar.seal()

suite "Type grammar":
  test "nested type forms expand only after all sources parse":
    let grammar = newOperatorRegistry()
    var calls = 0
    grammar.addTypeProduction(TypeProductionRule(identity: "example.maybe",
      pattern: combine(gpSequence, lit("Maybe"), lit("["), GrammarPattern(kind: gpType, text: "type"), lit("]")),
      expand: proc(types: seq[TypeRef], names: seq[string], span: SourceSpan): TypeRef =
        inc calls
        check names == @["type"]
        result = types[0]
        result.isOptional = true))
    grammar.seal()
    let code = "function test(Maybe[Box<Maybe[Int]>] x) returns Maybe[Int] { return none; }"
    var raw = parseProgramSyntax(lexAll(code), grammar)
    check calls == 0
    check raw.functions[0].parameters[0].typeRef.extensionIdentity == "example.maybe"
    let project = initProject(ptLibrary, @[
      initSourceUnit(1, "one.eido", code, "a"),
      initSourceUnit(2, "bad.eido", "function broken( {", "b")])
    expect ValueError: discard parseProject(project, {"a": grammar}.toTable)
    check calls == 0
    raw.expandProgram(grammar)
    check calls == 3
    let typ = raw.functions[0].parameters[0].typeRef
    check typ.name == "Box"
    check typ.isOptional
    check typ.arguments[0].name == "Int"
    check typ.arguments[0].isOptional
    check raw.functions[0].result.typeRef.isOptional

  test "competing type rules and core collisions reject without expansion":
    let pattern = combine(gpSequence, lit("Maybe"), lit("["), GrammarPattern(kind: gpType, text: "type"), lit("]"))
    var calls = 0
    let transform: TypeExpansion = proc(types: seq[TypeRef], names: seq[string], span: SourceSpan): TypeRef =
      inc calls
      TypeRef(span: span, name: "Int")
    let ambiguous = newOperatorRegistry()
    ambiguous.addTypeProduction(TypeProductionRule(identity: "a", pattern: pattern, expand: transform))
    ambiguous.addTypeProduction(TypeProductionRule(identity: "b", pattern: pattern, expand: transform))
    ambiguous.seal()
    expect ValueError: discard parseProgram(lexAll("function f() returns Maybe[Int] { return 1; }"), ambiguous)
    let core = newOperatorRegistry()
    core.addTypeProduction(TypeProductionRule(identity: "a", pattern: lit("Box"), expand: transform))
    core.seal()
    expect ValueError: discard parseProgram(lexAll("function f() returns Box { return 1; }"), core)
    check calls == 0

  test "type productions cannot contain value captures":
    let grammar = newOperatorRegistry()
    grammar.addTypeProduction(TypeProductionRule(identity: "a",
      pattern: combine(gpSequence, lit("Type"), capture("value")),
      expand: proc(types: seq[TypeRef], names: seq[string], span: SourceSpan): TypeRef =
        TypeRef(span: span, name: "Int")))
    expect ValueError: grammar.seal()
