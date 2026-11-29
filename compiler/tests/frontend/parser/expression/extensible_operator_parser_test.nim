import std/[unittest, tables]
import frontend/ast/expressions
import frontend/lexer/scanner
import frontend/grammar/operators
import frontend/parser/program_parser
import frontend/parser/project_parser
import source/[span, source_unit]
import project/model

## Parse an expression in a real function using a sealed registry.
proc parseExpr(text: string, grammar: OperatorRegistry = nil): Expr =
  let code = "function main() returns Int { return " & text & "; }"
  parseProgram(lexAll(code, grammar.extraCharacters()), grammar).functions[0].body[0].value

## Generic test transformer reuses structured operands rather than source text.
proc makeCall(name: string): OperatorExpansion =
  result = proc(operands: seq[Expr], span: SourceSpan): Expr =
    Expr(kind: ekCall, callee: name, arguments: operands, span: span)

## Install a group between adjacent core precedence levels.
proc between(registry: OperatorRegistry, name, stronger, weaker: string) =
  registry.addGroup(name)
  registry.strongerThan(stronger, name)
  registry.strongerThan(name, weaker)

suite "Extensible operator precedence":
  test "preserves left associativity and core prefix binding":
    let minus = parseExpr("10 - 3 - 2")
    check minus.op == boSubtract
    check minus.left.op == boSubtract
    let boolean = parseExpr("not 1 < 2 and false or true")
    check boolean.op == boOr
    check boolean.left.op == boAnd
    check boolean.left.left.unaryOp == uoNot
    check boolean.left.left.operand.op == boLess
    expect ValueError: discard parseExpr("1 == not true")
    expect ValueError: discard parseExpr("-not true")
    let relation = parseExpr("ref account.owner")
    check relation.relatedValue.kind == ekFieldAccess

  test "an opted-in symbolic infix lowers into structured core syntax":
    let grammar = newOperatorRegistry()
    grammar.between("example.pipe", "additive", "relational")
    grammar.addOperator(OperatorRule(identity: "example.pipeline", spelling: "|>",
      fixity: fxInfix, group: "example.pipe", associativity: assocLeft,
      expand: makeCall("apply")))
    grammar.seal()
    let expr = parseExpr("1 + 2 |> 3 * 4 |> 5", grammar)
    check expr.callee == "apply"
    check expr.arguments[0].callee == "apply"
    check expr.arguments[0].arguments[0].op == boAdd
    check expr.arguments[0].arguments[1].op == boMultiply
    check expr.arguments[1].intValue == 5
    expect ValueError: discard parseExpr("1 |> 2")
    expect ValueError: discard parseExpr("1 | > 2", grammar)

  test "supports right and non-associative operators and prefix/postfix":
    let grammar = newOperatorRegistry()
    grammar.between("example.power", "negation", "multiplicative")
    grammar.between("example.compare", "relational", "equality")
    grammar.addOperator(OperatorRule(identity: "example.power", spelling: "^",
      fixity: fxInfix, group: "example.power", associativity: assocRight, expand: makeCall("power")))
    grammar.addOperator(OperatorRule(identity: "example.compare", spelling: "~=",
      fixity: fxInfix, group: "example.compare", associativity: assocNone, expand: makeCall("compare")))
    grammar.addOperator(OperatorRule(identity: "example.abs", spelling: "~",
      fixity: fxPrefix, group: "negation", expand: makeCall("abs")))
    grammar.addOperator(OperatorRule(identity: "example.fact", spelling: "!",
      fixity: fxPostfix, group: "negation", expand: makeCall("fact")))
    grammar.seal()
    let power = parseExpr("2 ^ 3 ^ 4", grammar)
    check power.callee == "power"
    check power.arguments[1].callee == "power"
    check parseExpr("~3!", grammar).arguments[0].callee == "fact"
    expect ValueError: discard parseExpr("1 ~= 2 ~= 3", grammar)
    check parseExpr("(1 ~= 2) ~= 3", grammar).callee == "compare"
    check parseExpr("1 != 2", grammar).op == boNotEqual

  test "rejects unrelated precedence unless the user groups the expression":
    let grammar = newOperatorRegistry()
    for name in ["example.a", "example.b"]:
      grammar.between(name, "additive", "relational")
    grammar.addOperator(OperatorRule(identity: "example.a", spelling: "|>",
      fixity: fxInfix, group: "example.a", expand: makeCall("a")))
    grammar.addOperator(OperatorRule(identity: "example.b", spelling: "&>",
      fixity: fxInfix, group: "example.b", expand: makeCall("b")))
    grammar.seal()
    expect ValueError: discard parseExpr("1 |> 2 &> 3", grammar)
    expect ValueError: discard parseExpr("1 &> 2 |> 3", grammar)
    check parseExpr("(1 |> 2) &> 3", grammar).callee == "b"
    check parseExpr("1 |> (2 &> 3)", grammar).callee == "a"

  test "rejects duplicate identities, reserved syntax and precedence cycles":
    let grammar = newOperatorRegistry()
    let rule = OperatorRule(identity: "example.a", spelling: "|>",
      fixity: fxInfix, group: "additive", expand: makeCall("a"))
    grammar.addOperator(rule)
    expect ValueError: grammar.addOperator(rule)
    var reserved = rule
    reserved.identity = "example.other"
    reserved.spelling = "+"
    expect ValueError: grammar.addOperator(reserved)
    grammar.strongerThan("or", "additive")
    expect ValueError: grammar.seal()

  test "module activation does not affect other modules or generic closing tokens":
    let grammar = newOperatorRegistry()
    grammar.addOperator(OperatorRule(identity: "example.a", spelling: "|>",
      fixity: fxInfix, group: "additive", expand: makeCall("a")))
    grammar.seal()
    let project = initProject(ptLibrary, @[
      initSourceUnit(1, "a.eido", "function a() returns Int { return 1 |> 2; }", "a"),
      initSourceUnit(2, "b.eido", "function b() returns Int { return 3 + 4; }", "b")])
    let parsed = parseProject(project, {"a": grammar}.toTable)
    check parsed.functions[0].body[0].value.callee == "a"
    check parsed.functions[1].body[0].value.op == boAdd
    expect ValueError: discard parseProject(project, {"b": grammar}.toTable)
    let tokens = lexAll("List<List<Int>>", grammar.extraCharacters())
    check tokens[^3].lexeme == ">"
    check tokens[^2].lexeme == ">"
    expect ValueError: grammar.addGroup("after.seal")
