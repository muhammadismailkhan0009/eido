## Untyped expansion runs only after successful recognition of a source.
## The ordinary semantic pipeline sees only validated core syntax.
import ../ast/[expressions, statements, declarations, program]
import ../grammar/operators
import ../../diagnostics/errors

type ExpansionState = object
  grammar: OperatorRegistry
  remaining: int
  layoutBody: bool

## Expand type forms before qualification or specialization, including
## nested captures and types introduced by declaration transformations.
proc expandType(state: var ExpansionState, typ: var TypeRef, depth = 0) =
  dec state.remaining
  if state.remaining < 0 or depth > 512: failAt(typ.span, "type expansion budget exceeded")
  for arg in typ.arguments.mitems: state.expandType(arg, depth + 1)
  if typ.extensionIdentity.len == 0: return
  if state.layoutBody: failAt(typ.span, "type extensions in replayed layout bodies are not supported")
  for rule in state.grammar.registeredTypeProductions():
    if rule.identity == typ.extensionIdentity:
      let original = typ
      typ = rule.expand(original.arguments, original.extensionCaptures, original.span)
      if typ.name.len == 0: failAt(original.span, "empty type transformation")
      typ.isOptional = typ.isOptional or original.isOptional
      state.expandType(typ, depth + 1)
      return
  failAt(typ.span, "missing type transformation: " & typ.extensionIdentity)

## Expand one expression bottom-up with a bounded node/recursion budget.
proc expandExpr(state: var ExpansionState, expr: var Expr, depth = 0) =
  if expr.isNil: return
  dec state.remaining
  if state.remaining < 0 or depth > 512:
    failAt(expr.span, "untyped expansion budget exceeded")
  case expr.kind
  of ekExtension:
    if state.layoutBody:
      failAt(expr.span, "syntax extensions in replayed layout bodies are not supported yet")
    for i, operand in expr.extensionOperands.mpairs:
      if expr.extensionScope.isScopeValue(i) or i == expr.extensionScope.bodyIndex:
        state.expandExpr(operand, depth + 1)
    if not expr.typedExpansion.isNil: return
    let identity = expr.extensionIdentity
    let span = expr.span
    var generated: Expr
    for rule in state.grammar.registeredOperators():
      if rule.identity == identity:
        generated = rule.expandOperator(expr.extensionOperands, span)
        break
    if generated.isNil:
      for rule in state.grammar.registeredProductions():
        if rule.identity == identity:
          if not rule.typedExpand.isNil:
            expr.typedExpansion = rule.typedExpand
            return
          generated = rule.expand(expr.extensionOperands, expr.extensionCaptures, span)
          break
    if generated.isNil: failAt(span, "missing or empty syntax transformation: " & identity)
    expr = generated
    state.expandExpr(expr, depth + 1)
  of ekCall:
    for child in expr.arguments.mitems: state.expandExpr(child, depth + 1)
  of ekTypeReference: state.expandType(expr.referencedTypeRef)
  of ekConstruct:
    state.expandType(expr.constructionTypeRef)
    for field in expr.fields.mitems: state.expandExpr(field.value, depth + 1)
  of ekClassRelation: state.expandExpr(expr.relatedValue, depth + 1)
  of ekFieldAccess: state.expandExpr(expr.target, depth + 1)
  of ekMethodCall:
    state.expandExpr(expr.receiver, depth + 1)
    for child in expr.methodArguments.mitems: state.expandExpr(child, depth + 1)
  of ekUnary: state.expandExpr(expr.operand, depth + 1)
  of ekBinary:
    state.expandExpr(expr.left, depth + 1)
    state.expandExpr(expr.right, depth + 1)
  else: discard

## Expand a complete block and preserve the core parser's return-last rule.
proc expandBlock(state: var ExpansionState, body: var seq[Stmt], depth: int)

## Traverse every expression-bearing statement before ordinary analysis.
proc expandStmt(state: var ExpansionState, stmt: var Stmt, depth = 0) =
  if stmt.isNil: return
  dec state.remaining
  if state.remaining < 0 or depth > 512:
    failAt(stmt.span, "statement expansion budget exceeded")
  case stmt.kind
  of skExtension:
    if state.layoutBody: failAt(stmt.span, "syntax extensions in replayed layout bodies are not supported yet")
    for capture in stmt.extensionCaptures.mitems:
      if capture.isBlock:
        state.expandBlock(capture.body, depth + 1)
      else: state.expandExpr(capture.value)
    let identity = stmt.extensionIdentity
    let span = stmt.span
    var generated: Stmt
    for rule in state.grammar.registeredStatementProductions():
      if rule.identity == identity:
        if not rule.typedBlockExpand.isNil:
          if stmt.extensionCaptures.len != 1 or not stmt.extensionCaptures[0].isBlock or
              stmt.extensionCaptures[0].name != rule.blockCapture:
            failAt(span, "typed block requires exactly its registered block capture")
          # Provisional ordinary lexical projection. Never emitted: the typed
          # transformer must produce an independently checked replacement.
          stmt = Stmt(kind: skIf, span: span, condition: Expr(kind: ekBoolean,
            span: span, boolValue: true), thenBranch: stmt.extensionCaptures[0].body,
            typedRegionExpansion: rule.typedBlockExpand)
          return
        generated = rule.expand(stmt.extensionCaptures, span)
        break
    if generated.isNil: failAt(span, "missing or empty statement transformation: " & identity)
    stmt = generated
    state.expandStmt(stmt, depth + 1)
  of skVar: state.expandExpr(stmt.initializer)
  of skAssign:
    state.expandExpr(stmt.target)
    state.expandExpr(stmt.assignedValue)
  of skCall:
    state.expandExpr(stmt.call)
    if stmt.call.kind notin {ekCall, ekMethodCall}:
      failAt(stmt.span, "only a function or method call may be used as an expression statement")
  of skReturn: state.expandExpr(stmt.value)
  of skIf:
    state.expandExpr(stmt.condition)
    state.expandBlock(stmt.thenBranch, depth + 1)
    state.expandBlock(stmt.elseBranch, depth + 1)
  of skExists:
    state.expandExpr(stmt.existsTarget)
    state.expandBlock(stmt.existsBody, depth + 1)
  of skWhile:
    state.expandExpr(stmt.whileCondition)
    state.expandBlock(stmt.body, depth + 1)
  of skFor:
    state.expandStmt(stmt.forInitializer, depth + 1)
    state.expandExpr(stmt.forCondition)
    state.expandStmt(stmt.forUpdate, depth + 1)
    state.expandBlock(stmt.forBody, depth + 1)
  of skBreak, skContinue: discard

## Apply ordinary block-shape constraints to generated and spliced statements.
proc expandBlock(state: var ExpansionState, body: var seq[Stmt], depth: int) =
  for i, stmt in body.mpairs:
    state.expandStmt(stmt, depth)
    if stmt.kind == skReturn and i != body.high:
      failAt(stmt.span, "generated return must end its containing block")

## Expand contracts and callable bodies using the same source grammar.
proc expandFunction(state: var ExpansionState, fn: var FunctionDecl) =
  for parameter in fn.parameters.mitems: state.expandType(parameter.typeRef)
  if fn.result.kind == frrSingle: state.expandType(fn.result.typeRef)
  for clause in fn.requires.mitems: state.expandExpr(clause)
  for clause in fn.ensures.mitems: state.expandExpr(clause)
  state.expandBlock(fn.body, 0)

## Lower every pending extension from a successfully parsed source unit.
proc expandProgram*(program: var Program, grammar: OperatorRegistry) =
  if grammar.isNil: return
  var state = ExpansionState(grammar: grammar, remaining: 1000000)
  # Declaration expansions are complete before any name/symbol collection.
  # Expand their captures after the full project has been recognized.
  for pending in program.pendingDeclarations.mitems:
    for capture in pending.captures.mitems:
      if capture.isType: state.expandType(capture.capturedType)
      elif capture.isBlock: state.expandBlock(capture.body, 0)
      else: state.expandExpr(capture.value)
    var found = false
    for rule in grammar.registeredDeclarationProductions():
      if rule.identity == pending.identity:
        let generated = rule.expand(pending.captures, pending.span)
        if generated.functions.len + generated.classes.len != 1 or
            generated.imports.len + generated.interfaces.len + generated.layouts.len +
            generated.layoutConfigCalls.len + generated.pendingDeclarations.len != 0:
          failAt(pending.span, "declaration expansion must produce one core function or class")
        program.functions.add generated.functions
        program.classes.add generated.classes
        found = true
        break
    if not found: failAt(pending.span, "missing declaration transformation: " & pending.identity)
  program.pendingDeclarations = @[]
  for fn in program.functions.mitems: state.expandFunction(fn)
  for cls in program.classes.mitems:
    for typ in cls.implements.mitems:
      state.expandType(typ)
      if typ.isOptional: failAt(typ.span, "implemented interface type cannot be optional")
    for field in cls.fields.mitems:
      state.expandType(field.typeRef)
      state.expandExpr(field.initializer)
    for clause in cls.invariants.mitems: state.expandExpr(clause)
    for fn in cls.methods.mitems: state.expandFunction(fn)
    state.layoutBody = true
    for fn in cls.layoutConfigMethods.mitems: state.expandFunction(fn)
    state.layoutBody = false
  for contract in program.interfaces.mitems:
    for fn in contract.methods.mitems: state.expandFunction(fn)
  state.layoutBody = true
  for layout in program.layouts.mitems:
    state.expandType(layout.targetType)
    state.expandBlock(layout.body, 0)
  state.layoutBody = false
  for call in program.layoutConfigCalls.mitems: state.expandExpr(call.call)
