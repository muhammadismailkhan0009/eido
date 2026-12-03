## Compile-time operator registry. Its precedence relation is a partial order;
## unrelated extensions never acquire meaning from registration order.
import std/[tables, sets, strutils, sequtils]
import ../ast/expressions
import ../ast/statements
import ../ast/program
import ../lexer/token
import ../lexer/keywords
import ../lexer/scanner
import ../../source/span
import ../../diagnostics/errors

type
  Fixity* = enum fxPrefix, fxInfix, fxPostfix
  Associativity* = enum assocLeft, assocRight, assocNone
  PrecedenceRelation* = enum prWeaker, prEqual, prStronger, prUnrelated
  OperatorExpansion* = proc(operands: seq[Expr], span: SourceSpan): Expr {.closure.}
  ProductionExpansion* = proc(operands: seq[Expr], captures: seq[string], span: SourceSpan): Expr {.closure.}
  PatternKind* = enum gpLiteral, gpExpression, gpIdentifier, gpCategory,
    gpSequence, gpChoice, gpOptional, gpRepeat, gpSeparated, gpLookahead, gpBlock, gpType
  GrammarPattern* = ref object
    kind*: PatternKind
    text*: string
    region*: string
    children*: seq[GrammarPattern]
  ProductionRule* = object
    identity*: string
    region*: string
    pattern*: GrammarPattern
    expand*: ProductionExpansion
    typedExpand*: TypedExpansion
    scoped*: bool
    parameterCapture*, bindingCapture*, valueCapture*, bodyCapture*: string
  StatementExpansion* = proc(captures: seq[GrammarCapture], span: SourceSpan): Stmt {.closure.}
  StatementProductionRule* = object
    identity*: string
    region*: string
    pattern*: GrammarPattern
    expand*: StatementExpansion
    typedBlockExpand*: TypedRegionExpansion
    blockCapture*: string
  DeclarationExpansion* = proc(captures: seq[GrammarCapture], span: SourceSpan): Program {.closure.}
  DeclarationProductionRule* = object
    identity*: string
    pattern*: GrammarPattern
    expand*: DeclarationExpansion
  TypeExpansion* = proc(types: seq[TypeRef], names: seq[string], span: SourceSpan): TypeRef {.closure.}
  TypeProductionRule* = object
    identity*: string
    pattern*: GrammarPattern
    expand*: TypeExpansion
  OperatorRule* = object
    identity*: string
    spelling*: string
    fixity*: Fixity
    group*: string
    associativity*: Associativity
    expand*: OperatorExpansion
  PrecedenceEdge* = tuple[stronger, weaker: string]
  OperatorRegistry* = ref object
    rules: seq[OperatorRule]
    edges: seq[PrecedenceEdge]
    groups: HashSet[string]
    closure: Table[string, HashSet[string]]
    sealed: bool
    categories: Table[string, GrammarPattern]
    productions: seq[ProductionRule]
    statementProductions: seq[StatementProductionRule]
    declarationProductions: seq[DeclarationProductionRule]
    typeProductions: seq[TypeProductionRule]

const
  CoreGroups* = ["or", "and", "not", "equality", "relational",
                 "additive", "multiplicative", "negation", "primary"]
  CoreSpellings = ["or", "and", "not", "==", "!=", "<", "<=", ">", ">=",
                   "+", "-", "*", "/", "copy", "ref", ".", "=", "?", ":"]
  MaxGroups = 128
  MaxOperators = 256
  MaxEdges = 1024
  ExtraOperatorChars* = {'|', '&', '%', '^', '~', '@', '$', '!'}

## Allocate a private, initially mutable registry with the fixed core ordering.
proc newOperatorRegistry*(): OperatorRegistry =
  result = OperatorRegistry()
  for i, group in CoreGroups:
    result.groups.incl group
    if i > 0:
      result.edges.add (group, CoreGroups[i - 1])

## Prevent mutation after validation; parsers share only sealed registries.
proc requireMutable(registry: OperatorRegistry) =
  if registry.isNil or registry.sealed:
    raise newException(ValueError, "operator registry is absent or sealed")

## Declare a namespaced precedence group before registering its constraints.
proc addGroup*(registry: OperatorRegistry, name: string) =
  registry.requireMutable()
  if registry.groups.len >= MaxGroups:
    raise newException(ValueError, "precedence group budget exceeded")
  if name.len == 0 or name.len > 512 or name in registry.groups:
    raise newException(ValueError, "duplicate or empty precedence group: " & name)
  registry.groups.incl name

## Express precedence independently of import/registration order.
proc strongerThan*(registry: OperatorRegistry, stronger, weaker: string) =
  registry.requireMutable()
  if stronger notin registry.groups or weaker notin registry.groups:
    raise newException(ValueError, "unknown precedence group")
  if (stronger, weaker) in registry.edges: return
  if registry.edges.len >= MaxEdges:
    raise newException(ValueError, "precedence constraint budget exceeded")
  registry.edges.add (stronger, weaker)

## Restrict the first operator slice to contextual punctuation and infix words.
## Longer punctuation is matched over stable core tokens, not re-tokenized.
proc validSpelling(rule: OperatorRule): bool =
  if rule.spelling.len == 0 or rule.spelling in CoreSpellings: return false
  let word = rule.spelling[0] in {'a'..'z', 'A'..'Z', '_'}
  if word:
    return rule.fixity == fxInfix and keywordKind(rule.spelling) == tkIdentifier and
      rule.spelling.allCharsInSet({'a'..'z', 'A'..'Z', '0'..'9', '_'})
  # Require an additional punctuation character so core-only punctuation
  # cannot accidentally reinterpret existing valid core programs.
  var extra = false
  for c in rule.spelling:
    if c notin ExtraOperatorChars + {'+', '-', '*', '/', '<', '>', '='}:
      return false
    if c in ExtraOperatorChars: extra = true
  extra and "//" notin rule.spelling and rule.spelling[0] in ExtraOperatorChars

## Register a general operator transformation, without any domain-specific rule.
proc addOperator*(registry: OperatorRegistry, rule: OperatorRule) =
  registry.requireMutable()
  if registry.rules.len >= MaxOperators:
    raise newException(ValueError, "operator registration budget exceeded")
  if rule.identity.len == 0 or rule.identity.len > 1024 or rule.spelling.len > 64 or rule.expand.isNil or not rule.validSpelling():
    raise newException(ValueError, "invalid or reserved operator: " & rule.spelling)
  if rule.group notin registry.groups or rule.group == "primary":
    raise newException(ValueError, "invalid operator precedence group: " & rule.group)
  for existing in registry.rules:
    if existing.identity == rule.identity or
        (existing.spelling == rule.spelling and existing.fixity == rule.fixity):
      raise newException(ValueError, "conflicting operator: " & rule.spelling)
    # Infix and postfix share the same grammatical position.
    if existing.spelling == rule.spelling and existing.fixity != fxPrefix and
        rule.fixity != fxPrefix:
      raise newException(ValueError, "conflicting infix/postfix operator: " & rule.spelling)
  for existing in registry.productions:
    if existing.identity == rule.identity:
      raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  for existing in registry.statementProductions:
    if existing.identity == rule.identity:
      raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  for existing in registry.declarationProductions:
    if existing.identity == rule.identity: raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  for existing in registry.typeProductions:
    if existing.identity == rule.identity: raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  registry.rules.add rule

## Declare a named category with one composable rule tree.
proc addCategory*(registry: OperatorRegistry, name: string, pattern: GrammarPattern) =
  registry.requireMutable()
  if name.len == 0 or name in registry.categories or registry.categories.len >= 128:
    raise newException(ValueError, "duplicate/invalid grammar category: " & name)
  registry.categories[name] = pattern

## Register an expression production with its independently authored transformer.
proc addProduction*(registry: OperatorRegistry, rule: ProductionRule) =
  registry.requireMutable()
  if rule.identity.len == 0 or rule.pattern.isNil or (rule.expand.isNil == rule.typedExpand.isNil) or registry.productions.len >= 256:
    raise newException(ValueError, "invalid grammar production")
  for other in registry.productions:
    if other.identity == rule.identity:
      raise newException(ValueError, "duplicate grammar production: " & rule.identity)
  for other in registry.rules:
    if other.identity == rule.identity:
      raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  for existing in registry.statementProductions:
    if existing.identity == rule.identity:
      raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  for existing in registry.declarationProductions:
    if existing.identity == rule.identity: raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  if rule.scoped:
    let names = [rule.parameterCapture, rule.bindingCapture, rule.valueCapture, rule.bodyCapture]
    if rule.typedExpand.isNil or names.anyIt(it.len == 0) or names.toHashSet.len != names.len:
      raise newException(ValueError, "invalid scoped production capture names")
  for existing in registry.typeProductions:
    if existing.identity == rule.identity: raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  registry.productions.add rule

## Register a statement production with a structured statement transformer.
proc addStatementProduction*(registry: OperatorRegistry, rule: StatementProductionRule) =
  registry.requireMutable()
  if rule.identity.len == 0 or rule.pattern.isNil or (rule.expand.isNil == rule.typedBlockExpand.isNil) or registry.statementProductions.len >= 256:
    raise newException(ValueError, "invalid statement grammar production")
  for other in registry.statementProductions:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate statement production")
  for other in registry.productions:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  for other in registry.rules:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  for existing in registry.declarationProductions:
    if existing.identity == rule.identity: raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  for existing in registry.typeProductions:
    if existing.identity == rule.identity: raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  registry.statementProductions.add rule

## Register a pre-semantic, top-level declaration transformation.
proc addDeclarationProduction*(registry: OperatorRegistry, rule: DeclarationProductionRule) =
  registry.requireMutable()
  if rule.identity.len == 0 or rule.pattern.isNil or rule.expand.isNil or registry.declarationProductions.len >= 256:
    raise newException(ValueError, "invalid declaration grammar production")
  for other in registry.declarationProductions:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  for other in registry.statementProductions:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  for other in registry.productions:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  for other in registry.rules:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  for existing in registry.typeProductions:
    if existing.identity == rule.identity: raise newException(ValueError, "duplicate extension identity: " & rule.identity)
  registry.declarationProductions.add rule

## Check pattern shape, category references and a bounded acyclic rule graph.
proc validatePattern(registry: OperatorRegistry, pattern: GrammarPattern,
    stack: var HashSet[string], budget: var int, depth: int): bool =
  if pattern.isNil or depth > 64 or budget <= 0:
    raise newException(ValueError, "grammar pattern budget exceeded")
  dec budget
  let count = pattern.children.len
  if pattern.region.len > 0 and pattern.kind != gpBlock:
    raise newException(ValueError, "grammar region activation requires a block capture")
  case pattern.kind
  of gpLiteral:
    if count != 0 or pattern.text.len == 0 or pattern.text.len > 64 or
        pattern.text.anyIt(it in {' ', '\t', '\n', '\r', '"', '\''}):
      raise newException(ValueError, "invalid grammar literal")
    let tokens = lexAll(pattern.text, ExtraOperatorChars)
    if tokens.len < 2 or tokens[^2].span.endOffset != pattern.text.len:
      raise newException(ValueError, "grammar literal must contain source tokens")
    return false
  of gpExpression, gpIdentifier, gpBlock, gpType:
    if count != 0 or pattern.text.len == 0 or pattern.text.len > 128:
      raise newException(ValueError, "invalid grammar capture")
    return false
  of gpCategory:
    if count != 0 or pattern.text notin registry.categories or pattern.text in stack:
      raise newException(ValueError, "unknown or recursive grammar category: " & pattern.text)
    stack.incl pattern.text
    result = registry.validatePattern(registry.categories[pattern.text], stack, budget, depth + 1)
    stack.excl pattern.text
    return
  of gpSequence, gpChoice:
    if count < 2: raise newException(ValueError, "grammar sequence/choice requires two or more children")
    result = pattern.kind == gpSequence
    for child in pattern.children:
      let nullable = registry.validatePattern(child, stack, budget, depth + 1)
      if pattern.kind == gpSequence: result = result and nullable
      else: result = result or nullable
    return
  of gpOptional, gpRepeat, gpLookahead:
    if count != 1: raise newException(ValueError, "invalid unary grammar pattern")
    let nullable = registry.validatePattern(pattern.children[0], stack, budget, depth + 1)
    if pattern.kind == gpRepeat and nullable:
      raise newException(ValueError, "nullable repetition is prohibited")
    return true
  of gpSeparated:
    if count != 2: raise newException(ValueError, "invalid separated grammar pattern")
    for child in pattern.children:
      if registry.validatePattern(child, stack, budget, depth + 1):
        raise newException(ValueError, "nullable separated pattern is prohibited")
    return false

## Every expression production must begin with a literal, possibly through a
## sequence/category; this prevents same-position recursion into Expression.
proc anchored(registry: OperatorRegistry, pattern: GrammarPattern): bool =
  case pattern.kind
  of gpLiteral: true
  of gpCategory: registry.anchored(registry.categories[pattern.text])
  of gpSequence: registry.anchored(pattern.children[0])
  of gpChoice:
    for child in pattern.children:
      if not registry.anchored(child): return false
    true
  else: false

## Determine whether a pattern contains a capture of the specified kind.
proc containsCapture(registry: OperatorRegistry, pattern: GrammarPattern, kind: PatternKind): bool =
  if pattern.kind == kind: return true
  if pattern.kind == gpCategory: return registry.containsCapture(registry.categories[pattern.text], kind)
  for child in pattern.children:
    if registry.containsCapture(child, kind): return true

## Restrict declaration starts to contextual identifiers, never core keywords.
proc declarationAnchor(registry: OperatorRegistry, pattern: GrammarPattern): bool =
  case pattern.kind
  of gpLiteral:
    let tokens = lexAll(pattern.text, ExtraOperatorChars)
    tokens.len == 2 and tokens[0].kind == tkIdentifier
  of gpCategory: registry.declarationAnchor(registry.categories[pattern.text])
  of gpSequence: registry.declarationAnchor(pattern.children[0])
  of gpChoice:
    for child in pattern.children:
      if not registry.declarationAnchor(child): return false
    true
  else: false

## Register a type-position production with a structured type transformer.
proc addTypeProduction*(registry: OperatorRegistry, rule: TypeProductionRule) =
  registry.requireMutable()
  if rule.identity.len == 0 or rule.pattern.isNil or rule.expand.isNil or registry.typeProductions.len >= 256:
    raise newException(ValueError, "invalid type grammar production")
  for other in registry.typeProductions:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  for other in registry.rules:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  for other in registry.productions:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  for other in registry.statementProductions:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  for other in registry.declarationProductions:
    if other.identity == rule.identity: raise newException(ValueError, "duplicate extension identity")
  registry.typeProductions.add rule

## Collect lexical region declarations through a validated acyclic grammar.
proc collectRegions(registry: OperatorRegistry, pattern: GrammarPattern,
    regions: var HashSet[string], budget: var int) =
  dec budget
  if budget < 0: raise newException(ValueError, "grammar region budget exceeded")
  if pattern.region.len > 0: regions.incl pattern.region
  if pattern.kind == gpCategory:
    registry.collectRegions(registry.categories[pattern.text], regions, budget)
  else:
    for child in pattern.children:
      registry.collectRegions(child, regions, budget)

## Check the complete category graph and top-level production progress.
proc validateProductions(registry: OperatorRegistry) =
  var budget = 32768
  var stack = initHashSet[string]()
  for name, pattern in registry.categories:
    discard registry.validatePattern(pattern, stack, budget, 0)
  for rule in registry.productions:
    if registry.validatePattern(rule.pattern, stack, budget, 0) or
        not registry.anchored(rule.pattern):
      raise newException(ValueError, "expression production needs a non-nullable literal anchor: " & rule.identity)
    if registry.containsCapture(rule.pattern, gpBlock) or registry.containsCapture(rule.pattern, gpType):
      raise newException(ValueError, "block/type capture is not supported in expression productions yet")
  for rule in registry.statementProductions:
    if registry.validatePattern(rule.pattern, stack, budget, 0) or not registry.anchored(rule.pattern):
      raise newException(ValueError, "statement production needs a non-nullable literal anchor: " & rule.identity)
    if registry.containsCapture(rule.pattern, gpType):
      raise newException(ValueError, "type capture is currently declaration-only")
  for rule in registry.declarationProductions:
    if registry.validatePattern(rule.pattern, stack, budget, 0) or not registry.declarationAnchor(rule.pattern):
      raise newException(ValueError, "declaration production needs a contextual identifier anchor: " & rule.identity)

  for rule in registry.typeProductions:
    if registry.validatePattern(rule.pattern, stack, budget, 0) or not registry.declarationAnchor(rule.pattern):
      raise newException(ValueError, "type production needs a contextual identifier anchor")
    for kind in [gpExpression, gpIdentifier, gpBlock]:
      if registry.containsCapture(rule.pattern, kind):
        raise newException(ValueError, "type productions permit only type captures")

  var regions: HashSet[string]
  for rule in registry.statementProductions:
    registry.collectRegions(rule.pattern, regions, budget)
  for rule in registry.declarationProductions:
    registry.collectRegions(rule.pattern, regions, budget)
  for rule in registry.productions:
    if rule.region.len > 0 and rule.region notin regions:
      raise newException(ValueError, "unknown lexical grammar region: " & rule.region)
  for rule in registry.statementProductions:
    if rule.region.len > 0 and rule.region notin regions:
      raise newException(ValueError, "unknown lexical grammar region: " & rule.region)

## Return validated type productions to the parser.
proc registeredTypeProductions*(registry: OperatorRegistry): seq[TypeProductionRule] =
  if registry.isNil: return @[]
  if not registry.sealed: raise newException(ValueError, "grammar registry must be sealed")
  registry.typeProductions

## Return validated production rules to the parser.
proc registeredProductions*(registry: OperatorRegistry): seq[ProductionRule] =
  if registry.isNil: return @[]
  if not registry.sealed: raise newException(ValueError, "grammar registry must be sealed")
  registry.productions

## Return validated statement productions to the statement parser.
proc registeredStatementProductions*(registry: OperatorRegistry): seq[StatementProductionRule] =
  if registry.isNil: return @[]
  if not registry.sealed: raise newException(ValueError, "grammar registry must be sealed")
  registry.statementProductions

## Return validated declaration productions to the top-level parser.
proc registeredDeclarationProductions*(registry: OperatorRegistry): seq[DeclarationProductionRule] =
  if registry.isNil: return @[]
  if not registry.sealed: raise newException(ValueError, "grammar registry must be sealed")
  registry.declarationProductions

## Look up a previously validated category.
proc categoryPattern*(registry: OperatorRegistry, name: string): GrammarPattern =
  registry.categories[name]

## Validate graph closure and associativity, then freeze the grammar.
proc seal*(registry: OperatorRegistry) =
  registry.requireMutable()
  var closure = initTable[string, HashSet[string]]()
  for group in registry.groups:
    closure[group] = initHashSet[string]()
  for edge in registry.edges:
    closure[edge.stronger].incl edge.weaker
  for k in registry.groups:
    for i in registry.groups:
      if k in closure[i]:
        for j in closure[k]:
          closure[i].incl j
  for group in registry.groups:
    if group in closure[group]:
      raise newException(ValueError, "cyclic operator precedence: " & group)
  for rule in registry.rules:
    if rule.group notin closure["primary"] or "or" notin closure[rule.group] and rule.group != "or":
      raise newException(ValueError, "operator must bind between core primary and or: " & rule.spelling)
    if rule.fixity == fxInfix:
      if rule.group in CoreGroups and rule.group notin ["not", "negation"] and
          rule.associativity != assocLeft:
        raise newException(ValueError, "core infix precedence is left associative")
      for other in registry.rules:
        if other.fixity == fxInfix and other.group == rule.group and
            other.associativity != rule.associativity:
          raise newException(ValueError, "inconsistent associativity in group: " & rule.group)
  registry.validateProductions()
  registry.closure = closure
  registry.sealed = true

## Compare precedence, preserving genuinely incomparable extension groups.
proc relation*(registry: OperatorRegistry, first, second: string): PrecedenceRelation =
  if first == second: return prEqual
  if first in CoreGroups and second in CoreGroups:
    var a, b: int
    for i, name in CoreGroups:
      if name == first: a = i
      if name == second: b = i
    return if a > b: prStronger else: prWeaker
  if registry.isNil or not registry.sealed:
    raise newException(ValueError, "operator registry must be sealed")
  if second in registry.closure.getOrDefault(first): return prStronger
  if first in registry.closure.getOrDefault(second): return prWeaker
  prUnrelated

## Expose only validated rules to parser consumers.
proc registeredOperators*(registry: OperatorRegistry): seq[OperatorRule] =
  if registry.isNil: return @[]
  if not registry.sealed:
    raise newException(ValueError, "operator registry must be sealed")
  registry.rules

## Collect additional punctuation from declarative grammar literals.
proc patternCharacters(pattern: GrammarPattern): set[char] =
  if pattern.kind == gpLiteral:
    for c in pattern.text:
      if c in ExtraOperatorChars: result.incl c
  for child in pattern.children: result = result + patternCharacters(child)

## Return only extra punctuation required by explicitly enabled grammar.
proc extraCharacters*(registry: OperatorRegistry): set[char] =
  for rule in registry.registeredOperators():
    for c in rule.spelling:
      if c in ExtraOperatorChars: result.incl c

  if not registry.isNil:
    for pattern in registry.categories.values: result = result + patternCharacters(pattern)
    for rule in registry.registeredProductions(): result = result + patternCharacters(rule.pattern)
    for rule in registry.registeredStatementProductions(): result = result + patternCharacters(rule.pattern)
    for rule in registry.registeredDeclarationProductions(): result = result + patternCharacters(rule.pattern)
    for rule in registry.registeredTypeProductions(): result = result + patternCharacters(rule.pattern)

## Convert core tokens into binding rules without giving extensions core ownership.
proc coreInfix*(token: Token): tuple[found: bool, group: string, op: BinaryOp] =
  let pair =
    case token.kind
    of tkOr: ("or", boOr)
    of tkAnd: ("and", boAnd)
    of tkEqualEqual: ("equality", boEqual)
    of tkBangEqual: ("equality", boNotEqual)
    of tkLess: ("relational", boLess)
    of tkLessEqual: ("relational", boLessEqual)
    of tkGreater: ("relational", boGreater)
    of tkGreaterEqual: ("relational", boGreaterEqual)
    of tkPlus: ("additive", boAdd)
    of tkMinus: ("additive", boSubtract)
    of tkStar: ("multiplicative", boMultiply)
    of tkSlash: ("multiplicative", boDivide)
    else: ("", boAdd)
  (pair[0].len > 0, pair[0], pair[1])

## Reject invalid expansion results at the original extension source location.
proc expandOperator*(rule: OperatorRule, operands: seq[Expr], span: SourceSpan): Expr =
  result = rule.expand(operands, span)
  if result.isNil:
    failAt(span, "operator expansion returned no expression: " & rule.identity)
