## Authorized build-machine syntax worker sessions and validated expression
## recipes. No extension-specific code is emitted into target programs.
import std/[sequtils, json, os, osproc, tempfiles, monotimes, times, tables, strutils, sets, algorithm]
import host
import ../project/model
import ../project/modules/model as moduleModel
import ../frontend/grammar/operators
import ../frontend/ast/[expressions, statements, declarations, program]
import ../frontend/lexer/[scanner, token]
import ../frontend/parser/[core, expression_parser]
import ../source/span
import ../diagnostics/errors

const
  GrammarApi = staticRead("../../compile_time/api/syntax/Grammar.eido")
  SyntaxApi = staticRead("../../compile_time/api/syntax/Syntax.eido")
  SemanticApi = staticRead("../../compile_time/api/syntax/Semantic.eido")
  HostApi = staticRead("../../compile_time/api/syntax/MacroHost.eido")
  NativeBridge = staticRead("../../compile_time/native/syntax_worker.nim")
  MaxMessageBytes = 4 * 1024 * 1024
  MaxNodes = 4096
  MaxRequests = 100000

type
  SyntaxWorker = ref object
    provider: string
    process: Process
    directory: string
    requestId: int
    cache: Table[string, JsonNode]
    cacheBytes: int
    registration: JsonNode
  SyntaxSession* = ref object
    grammars*: Table[string, OperatorRegistry]
    workers: Table[string, SyntaxWorker]

## Stop a native worker, bound the graceful wait, and delete its private mailbox.
proc closeWorker(worker: SyntaxWorker) =
  if worker.isNil: return
  if not worker.process.isNil:
    try:
      writeFile(worker.directory / "stop", "")
      if worker.process.waitForExit(250) == -1:
        worker.process.terminate()
        if worker.process.waitForExit(250) == -1:
          worker.process.kill()
          discard worker.process.waitForExit()
    finally:
      worker.process.close()
      worker.process = nil
  if worker.directory.len > 0 and dirExists(worker.directory):
    removeDir(worker.directory)

## Close all sessions, including after a failed expansion or registration.
proc close*(session: SyntaxSession) =
  if session.isNil: return
  for worker in session.workers.values:
    worker.closeWorker()
  session.workers.clear()
  session.grammars.clear()

## Exchange one versioned, size-bounded message with the persistent worker.
## Files are atomically published, so partial records cannot be read.
proc exchange(worker: SyntaxWorker, request: JsonNode): JsonNode =
  inc worker.requestId
  if worker.requestId > MaxRequests:
    raise newException(ValueError, "syntax worker request budget exceeded")
  request["version"] = %1
  request["request"] = %worker.requestId
  let data = $request
  if data.len > MaxMessageBytes:
    raise newException(ValueError, "syntax request too large")
  let outgoing = worker.directory / "request.json"
  let incoming = worker.directory / "response.json"
  let temporary = worker.directory / "request.tmp"
  writeFile(temporary, data)
  moveFile(temporary, outgoing)
  let start = getMonoTime()
  while not fileExists(incoming):
    if worker.process.peekExitCode() != -1 and not fileExists(incoming):
      raise newException(ValueError, "syntax worker exited before responding")
    if (getMonoTime() - start).inMilliseconds >= 10000:
      raise newException(ValueError, "syntax worker request timed out")
    sleep(1)
  if getFileSize(incoming) > MaxMessageBytes:
    raise newException(ValueError, "syntax response too large")
  result = parseFile(incoming)
  removeFile(incoming)
  if result.kind != JObject or result["version"].getInt() != 1 or
      result["request"].getInt() != worker.requestId:
    raise newException(ValueError, "invalid syntax response envelope")
  if result.hasKey("error"):
    let error = result["error"]
    if error.kind != JString or error.getStr().len > 4096:
      raise newException(ValueError, "invalid syntax worker diagnostic")
    raise newException(ValueError, "syntax worker: " & error.getStr())

## Start the provider's private Eido program once, after explicit authorization.
proc openWorker(provider: moduleModel.ModuleSpec): SyntaxWorker =
  var sources = @[
    CompileTimePhaseSource(entry: "Grammar.eido", text: GrammarApi),
    CompileTimePhaseSource(entry: "Syntax.eido", text: SyntaxApi),
    CompileTimePhaseSource(entry: "Semantic.eido", text: SemanticApi),
    CompileTimePhaseSource(entry: "MacroHost.eido", text: HostApi)]
  var manifest = "module: syntax_worker\nsources:\n  - Grammar.eido\n  - Syntax.eido\n  - Semantic.eido\n  - MacroHost.eido\n"
  for i, source in provider.syntaxSources:
    let entry = "Extension" & $i & ".eido"
    sources.add CompileTimePhaseSource(entry: entry, text: source.text)
    manifest.add "  - " & entry & "\n"
  let executable = prepareCompileTimeWorker(manifest, NativeBridge, sources)
  result = SyntaxWorker(provider: provider.canonicalName, directory: createTempDir("eido-syntax-", ""))
  try:
    result.process = startProcess(executable, args = @[result.directory],
      options = {poStdErrToStdOut})
    result.registration = result.exchange(%*{"kind": "register"})
  except:
    result.closeWorker()
    raise

## Require an object field before indexing untrusted protocol structure.
proc field(node: JsonNode, name: string): JsonNode =
  if node.isNil or node.kind != JObject or not node.hasKey(name):
    raise newException(ValueError, "missing syntax protocol field " & name)
  node[name]

## Demand a JSON array at a specific protocol field.
proc arrayField(node: JsonNode, name: string): JsonNode =
  result = node.field(name)
  if result.kind != JArray:
    raise newException(ValueError, "syntax protocol requires array " & name)

## Demand an integer field without coercion.
proc intField(node: JsonNode, name: string): int64 =
  let value = node.field(name)
  if value.kind != JInt:
    raise newException(ValueError, "syntax protocol requires integer " & name)
  value.getBiggestInt().int64

## Demand a bounded nonempty string field.
proc stringField(node: JsonNode, name: string): string =
  let value = node.field(name)
  if value.kind != JString:
    raise newException(ValueError, "syntax protocol requires string " & name)
  result = value.getStr()
  if result.len == 0 or result.len > 512:
    raise newException(ValueError, "invalid syntax string field " & name)

## Translate a core binary operation without interpreting extension names.
proc binaryKind(operation: string): BinaryOp =
  case operation
  of "+": boAdd
  of "-": boSubtract
  of "*": boMultiply
  of "/": boDivide
  of "==": boEqual
  of "!=": boNotEqual
  of "<": boLess
  of "<=": boLessEqual
  of ">": boGreater
  of ">=": boGreaterEqual
  of "and": boAnd
  of "or": boOr
  else: raise newException(ValueError, "unknown core binary operation: " & operation)

## Clone one source type reference without sharing mutable generic arguments.
proc cloneType(source: TypeRef, budget: var int, depth = 0): TypeRef =
  dec budget
  if budget < 0 or depth > 256: raise newException(ValueError, "expanded type tree budget exceeded")
  result = source
  result.arguments = @[]
  for arg in source.arguments: result.arguments.add cloneType(arg, budget, depth + 1)

## Clone a standalone type under the same hard bound.
proc cloneType(source: TypeRef): TypeRef =
  var budget = 100000
  cloneType(source, budget)

## Materialize a tree from recipe handles; later compiler stages mutate AST
## nodes, so repeated references must not share mutable expression objects.
proc materialize(source: Expr, budget: var int, depth = 0): Expr =
  if source.isNil: return nil
  dec budget
  if budget < 0 or depth > 512:
    raise newException(ValueError, "expanded expression tree budget exceeded")
  new(result)
  result[] = source[]
  case source.kind
  of ekTypeReference:
    result.referencedTypeRef = cloneType(source.referencedTypeRef)
  of ekCall:
    result.arguments = @[]
    for arg in source.arguments: result.arguments.add materialize(arg, budget, depth + 1)
  of ekConstruct:
    result.constructionTypeRef = cloneType(source.constructionTypeRef)
    result.fields = @[]
    for field in source.fields:
      var copied = field
      copied.value = materialize(field.value, budget, depth + 1)
      result.fields.add copied
  of ekClassRelation:
    result.relatedValue = materialize(source.relatedValue, budget, depth + 1)
  of ekFieldAccess:
    result.target = materialize(source.target, budget, depth + 1)
  of ekMethodCall:
    result.receiver = materialize(source.receiver, budget, depth + 1)
    result.methodArguments = @[]
    for arg in source.methodArguments: result.methodArguments.add materialize(arg, budget, depth + 1)
  of ekUnary:
    result.operand = materialize(source.operand, budget, depth + 1)
  of ekBinary:
    result.left = materialize(source.left, budget, depth + 1)
    result.right = materialize(source.right, budget, depth + 1)
  of ekExtension:
    if source.typedExpansion.isNil: raise newException(ValueError, "unexpanded expression in syntax recipe")
    result.extensionOperands = @[]
    for child in source.extensionOperands: result.extensionOperands.add materialize(child, budget, depth + 1)
  else: discard

## Clone a captured or generated statement before placing it in core syntax.
proc materializeStmt(source: Stmt, budget: var int, depth = 0): Stmt =
  if source.isNil: return nil
  dec budget
  if budget < 0 or depth > 512:
    raise newException(ValueError, "expanded statement tree budget exceeded")
  new(result)
  result[] = source[]
  case source.kind
  of skVar: result.initializer = materialize(source.initializer, budget, depth + 1)
  of skAssign:
    result.target = materialize(source.target, budget, depth + 1)
    result.assignedValue = materialize(source.assignedValue, budget, depth + 1)
  of skCall: result.call = materialize(source.call, budget, depth + 1)
  of skReturn: result.value = materialize(source.value, budget, depth + 1)
  of skIf:
    result.condition = materialize(source.condition, budget, depth + 1)
    result.thenBranch = @[]; result.elseBranch = @[]
    for child in source.thenBranch: result.thenBranch.add materializeStmt(child, budget, depth + 1)
    for child in source.elseBranch: result.elseBranch.add materializeStmt(child, budget, depth + 1)
  of skExists:
    result.existsTarget = materialize(source.existsTarget, budget, depth + 1)
    result.existsBody = @[]
    for child in source.existsBody: result.existsBody.add materializeStmt(child, budget, depth + 1)
  of skWhile:
    result.whileCondition = materialize(source.whileCondition, budget, depth + 1)
    result.body = @[]
    for child in source.body: result.body.add materializeStmt(child, budget, depth + 1)
  of skFor:
    result.forInitializer = materializeStmt(source.forInitializer, budget, depth + 1)
    result.forCondition = materialize(source.forCondition, budget, depth + 1)
    result.forUpdate = materializeStmt(source.forUpdate, budget, depth + 1)
    result.forBody = @[]
    for child in source.forBody: result.forBody.add materializeStmt(child, budget, depth + 1)
  of skBreak, skContinue: discard
  of skExtension: raise newException(ValueError, "unexpanded statement in syntax recipe")

type
  RecipeKind = enum rnExpression, rnStatement, rnBlock, rnSymbol, rnType, rnFunction, rnClass, rnPrivateHelper, rnPrivateAdapter, rnScopedAdapter, rnQuotation
  RecipeNode = object
    weight: int
    rawCapture: bool
    privateOnly: bool
    parameterCaptures: HashSet[int]
    case kind: RecipeKind
    of rnExpression: expression: Expr
    of rnStatement: statement: Stmt
    of rnBlock: body: seq[Stmt]
    of rnSymbol: bindingKey: string
    of rnType: typeRef: TypeRef
    of rnFunction: fn: FunctionDecl
    of rnClass: cls: ClassDecl
    of rnPrivateHelper, rnPrivateAdapter: helperBody: Expr
    of rnScopedAdapter: discard
    of rnQuotation:
      templateText: string
      splices: Table[string, Expr]

## Clone declaration contents before ordinary qualification mutates them.
proc materializeFunction(source: FunctionDecl, budget: var int): FunctionDecl =
  result = source
  result.parameters = @[]
  for parameter in source.parameters:
    var copy = parameter
    copy.typeRef = cloneType(parameter.typeRef)
    result.parameters.add copy
  if source.result.kind == frrSingle:
    result.result.typeRef = cloneType(source.result.typeRef)
  result.requires = @[]; result.ensures = @[]; result.body = @[]
  for condition in source.requires: result.requires.add materialize(condition, budget)
  for condition in source.ensures: result.ensures.add materialize(condition, budget)
  for stmt in source.body: result.body.add materializeStmt(stmt, budget)

## Clone a generated class and all of its members independently.
proc materializeClass(source: ClassDecl, budget: var int): ClassDecl =
  result = source
  result.fields = @[]; result.implements = @[]; result.methods = @[]; result.invariants = @[]
  for field in source.fields:
    var copy = field
    copy.typeRef = cloneType(field.typeRef)
    copy.initializer = materialize(field.initializer, budget)
    result.fields.add copy
  for typ in source.implements: result.implements.add cloneType(typ)
  for meth in source.methods: result.methods.add materializeFunction(meth, budget)
  for condition in source.invariants: result.invariants.add materialize(condition, budget)

## Accept only ordinary local identifiers as template hole and function names.
proc quoteIdentifier(name: string): bool =
  if name.len == 0 or name.len > 128: return false
  let tokens = lexAll(name)
  tokens.len == 2 and tokens[0].kind == tkIdentifier and tokens[0].lexeme == name

## Parse a bounded core expression template and replace explicit holes with AST
## captures. Only calls written in the template receive the provider binding;
## inserted subtrees are never rewritten or reparsed.
proc instantiateQuotation(text: string, splices: Table[string, Expr], provider: string,
    span: SourceSpan, limit: int): tuple[expression: Expr, weight: int] =
  if text.len == 0 or text.len > 4096: raise newException(ValueError, "quotation text budget exceeded")
  let tokens = lexAll(text)
  if tokens.len > 512: raise newException(ValueError, "quotation token budget exceeded")
  var parser = initParser(tokens)
  let templateExpr = parser.parseExpression()
  if not parser.check(tkEof): raise newException(ValueError, "quotation must contain exactly one expression")
  var used = initHashSet[string]()
  var budget = limit
  ## Walk only the template, keeping splice identities unchanged.
  proc rewrite(source: Expr, depth = 0): Expr =
    if source.isNil or depth > 128:
      raise newException(ValueError, "quotation nesting limit exceeded")
    dec budget
    if budget < 0: raise newException(ValueError, "quotation size budget exceeded")
    new(result)
    result[] = source[]
    result.span = span
    case source.kind
    of ekCall:
      if source.callee == "splice":
        if source.arguments.len != 1 or source.arguments[0].kind != ekIdentifier:
          raise newException(ValueError, "quotation splice requires one named hole")
        let name = source.arguments[0].name
        if name notin splices: raise newException(ValueError, "missing quotation splice: " & name)
        used.incl name
        return materialize(splices[name], budget)
      if not quoteIdentifier(source.callee):
        raise newException(ValueError, "invalid definition-site function name")
      result.definitionModule = provider
      result.arguments = @[]
      for argument in source.arguments: result.arguments.add rewrite(argument, depth + 1)
    of ekBinary:
      result.left = rewrite(source.left, depth + 1)
      result.right = rewrite(source.right, depth + 1)
    of ekUnary: result.operand = rewrite(source.operand, depth + 1)
    of ekInteger, ekFloat, ekBoolean, ekChar, ekString, ekNone: discard
    else: raise newException(ValueError, "quotation currently permits literals, operators, splices and definition-site calls")
  result.expression = rewrite(templateExpr)
  result.weight = limit - budget
  if used.len != splices.len: raise newException(ValueError, "unused quotation splice")

## Reconstruct a typed recipe into ordinary AST nodes with invocation provenance.
## Generated local keys are in a compiler-only namespace that source lexing
## cannot express. The semantic analyzer assigns ordinary unique LocalIds.
proc applyRecipe(response: JsonNode, captures: seq[GrammarCapture], invocationSpan: SourceSpan,
    identity: string, typed: bool = false, declaration: bool = false, provider: string = "", typeExpansion: bool = false, typedBlock: bool = false): RecipeNode =
  let span = invocationSpan.withExpansionOrigin(if provider.len == 0: identity else: provider & "." & identity)
  var nodes: seq[RecipeNode]
  for capture in captures:
    if capture.isType:
      nodes.add RecipeNode(kind: rnType, typeRef: capture.capturedType,
        weight: max(1, capture.capturedType.span.endOffset - capture.capturedType.span.startOffset))
    elif capture.isBlock:
      var weight = 1
      for stmt in capture.body: weight += max(1, stmt.span.endOffset - stmt.span.startOffset)
      nodes.add RecipeNode(kind: rnBlock, weight: weight, body: capture.body)
    else:
      nodes.add RecipeNode(kind: rnExpression, expression: capture.value, rawCapture: true,
        weight: max(1, capture.value.span.endOffset - capture.value.span.startOffset))
  let recipe = response.arrayField("nodes")
  if recipe.len > MaxNodes: raise newException(ValueError, "syntax recipe node budget exceeded")
  var quotationBudget = 100000
  var rawCapture = false
  var privateOnly = false
  var parameterCaptures: HashSet[int]
  ## Resolve only earlier typed nodes; account for each insertion to bound DAG expansion.
  proc get(handle: int64, kind: RecipeKind, cost: var int): RecipeNode =
    if handle <= 0 or handle > nodes.len.int64:
      raise newException(ValueError, "invalid syntax recipe handle")
    result = nodes[int(handle - 1)]
    if result.kind != kind: raise newException(ValueError, "syntax recipe handle kind mismatch")
    rawCapture = rawCapture or result.rawCapture
    privateOnly = privateOnly or result.privateOnly
    for index in result.parameterCaptures: parameterCaptures.incl index
    cost += result.weight
    if cost > 100000: raise newException(ValueError, "expanded syntax size budget exceeded")
  ## A source-visible name must be an explicit identifier capture, not an
  ## arbitrary string or a generated expression. Binding is intentionally use-site.
  proc capturedName(handle: int64, cost: var int): string =
    let source = get(handle, rnExpression, cost).expression
    if handle > captures.len.int64 or source.kind != ekIdentifier:
      raise newException(ValueError, "declaration name must be a captured identifier")
    let tokens = lexAll(source.name)
    if tokens.len != 2 or tokens[0].kind != tkIdentifier or tokens[0].lexeme != source.name:
      raise newException(ValueError, "invalid captured declaration name")
    source.name
  for item in recipe:
    let kind = item.stringField("kind")
    if typedBlock and kind notin ["integer", "boolean", "floating", "string", "binary", "unary",
        "symbol", "reference", "variable", "assignment", "returnValue", "returnVoid",
        "emptyBlock", "blockOf", "concatBlocks", "ifElse"]:
      raise newException(ValueError, "typed block recipe cannot introduce unchecked names or calls: " & kind)
    if typed and kind notin ["integer", "boolean", "floating", "string", "binary", "unary",
        "helperParameter", "privateFunction", "helperCall", "adapterArgument", "privateAdapter", "adapterResult", "withResultField", "scopedAdapter"]:
      raise newException(ValueError, "typed expansion cannot introduce new names, calls or declarations: " & kind)
    if not declaration and kind in ["functionDeclaration", "withParameter", "withRequire",
        "withEnsure", "classDeclaration", "withBehavior", "withBehaviorUse", "withField", "withMethod", "withInterface", "withInvariant"]:
      raise newException(ValueError, "declaration builders require declaration expansion")
    if not typed and kind in ["helperParameter", "privateFunction", "helperCall", "adapterArgument", "privateAdapter", "adapterResult", "withResultField", "scopedAdapter"]:
      raise newException(ValueError, "private function generation requires typed expansion")
    rawCapture = false
    privateOnly = false
    parameterCaptures = initHashSet[int]()
    var value: RecipeNode
    var cost = 1
    template expr(field: string): Expr = get(item.intField(field), rnExpression, cost).expression
    template stmt(field: string): Stmt = get(item.intField(field), rnStatement, cost).statement
    template body(field: string): seq[Stmt] = get(item.intField(field), rnBlock, cost).body
    template symbol(field: string): string = get(item.intField(field), rnSymbol, cost).bindingKey
    case kind
    of "helperParameter":
      let handle = item.intField("capture")
      if handle <= 0 or handle > captures.len.int64 or nodes[int(handle - 1)].kind != rnExpression:
        raise newException(ValueError, "private helper parameter must refer to an original value capture")
      let index = int(handle - 1)
      parameterCaptures.incl index
      privateOnly = true
      value = RecipeNode(kind: rnExpression, expression: Expr(kind: ekIdentifier, span: span,
        name: helperParameterName(index)))
    of "helperCall":
      let handle = item.intField("capture")
      if handle <= 0 or handle > captures.len.int64 or
          nodes[int(handle - 1)].kind != rnExpression or
          nodes[int(handle - 1)].expression.kind != ekCall:
        raise newException(ValueError, "helperCall requires a resolved top-level call capture")
      let callee = nodes[int(handle - 1)].expression.callee
      var arguments: seq[Expr]
      for arg in item.arrayField("arguments"):
        if arg.kind != JInt: raise newException(ValueError, "invalid helper call argument handle")
        arguments.add get(arg.getBiggestInt().int64, rnExpression, cost).expression
      privateOnly = true
      value = RecipeNode(kind: rnExpression,
        expression: Expr(kind: ekCall, span: span, callee: callee, arguments: arguments))
    of "adapterArgument":
      let index = item.intField("index")
      if index < 0 or index >= 4096: raise newException(ValueError, "invalid adapter argument index")
      privateOnly = true
      value = RecipeNode(kind: rnExpression, expression: Expr(kind: ekIdentifier, span: span,
        name: adapterArgumentName(int(index))))
    of "scopedAdapter":
      value = RecipeNode(kind: rnScopedAdapter)
    of "adapterResult":
      privateOnly = true
      value = RecipeNode(kind: rnExpression,
        expression: Expr(kind: ekConstruct, span: span,
          constructionTypeRef: TypeRef(span: span, name: AdapterResultTypeName)))
    of "withResultField":
      let construction = expr("construction")
      if construction.kind != ekConstruct or construction.constructionTypeRef.name != AdapterResultTypeName:
        raise newException(ValueError, "expected adapter result construction")
      let name = item.stringField("name")
      let tokens = lexAll(name)
      if tokens.len != 4 or tokens[0].kind != tkIdentifier or tokens[1].kind != tkDot or tokens[2].kind != tkIdentifier or tokens[0].lexeme & "." & tokens[2].lexeme != name:
        raise newException(ValueError, "expected behavior-qualified adapter result field name")
      let field = ConstructionField(span: span, name: name, value: expr("value"))
      privateOnly = true
      value = RecipeNode(kind: rnExpression, expression: Expr(kind: ekConstruct,
        span: span, constructionTypeRef: construction.constructionTypeRef,
        fields: construction.fields & @[field]))
    of "privateFunction", "privateAdapter":
      let expression = expr("expression")
      if rawCapture:
        raise newException(ValueError, "private helper body must use explicit helper parameters instead of caller captures")
      if kind == "privateFunction":
        value = RecipeNode(kind: rnPrivateHelper, helperBody: expression)
      else:
        value = RecipeNode(kind: rnPrivateAdapter, helperBody: expression)
    of "optionalType":
      var typ = get(item.intField("type"), rnType, cost).typeRef
      typ.isOptional = true
      value = RecipeNode(kind: rnType, typeRef: typ)
    of "typeArgument":
      var typ = get(item.intField("base"), rnType, cost).typeRef
      if typ.isFunctionTypeRef or typ.isOptional or typ.extensionIdentity.len > 0:
        raise newException(ValueError, "generic base must be a nonoptional core nominal type")
      typ.arguments = typ.arguments & @[get(item.intField("type"), rnType, cost).typeRef]
      value = RecipeNode(kind: rnType, typeRef: typ)
    of "functionType":
      value = RecipeNode(kind: rnType, typeRef: TypeRef(span: span, name: FunctionTypeName))
    of "functionParameter", "functionResult":
      var typ = get(item.intField("signature"), rnType, cost).typeRef
      if typ.name != FunctionTypeName or typ.isOptional:
        raise newException(ValueError, "expected unfinished function type")
      typ.arguments = typ.arguments & @[get(item.intField("type"), rnType, cost).typeRef]
      if kind == "functionResult": typ.name = ReturningFunctionTypeName
      value = RecipeNode(kind: rnType, typeRef: typ)
    of "definitionCall":
      let name = item.stringField("name")
      if provider.len == 0 or not quoteIdentifier(name):
        raise newException(ValueError, "invalid definition-site function name")
      var arguments: seq[Expr]
      for arg in item.arrayField("arguments"):
        if arg.kind != JInt: raise newException(ValueError, "invalid definition-site argument handle")
        arguments.add get(arg.getBiggestInt().int64, rnExpression, cost).expression
      value = RecipeNode(kind: rnExpression, expression: Expr(kind: ekCall, span: span,
        callee: name, definitionModule: provider, arguments: arguments))
    of "quotation":
      let text = item.field("text")
      if text.kind != JString or text.getStr().len == 0 or text.getStr().len > 4096:
        raise newException(ValueError, "invalid quotation text")
      value = RecipeNode(kind: rnQuotation, templateText: text.getStr())
    of "quoteSplice":
      let quotation = get(item.intField("quotation"), rnQuotation, cost)
      let name = item.stringField("name")
      if not quoteIdentifier(name) or name in quotation.splices:
        raise newException(ValueError, "invalid or duplicate quotation splice")
      var splices = quotation.splices
      splices[name] = expr("expression")
      value = RecipeNode(kind: rnQuotation, templateText: quotation.templateText, splices: splices)
    of "instantiateQuote":
      let quotation = get(item.intField("quotation"), rnQuotation, cost)
      if provider.len == 0: raise newException(ValueError, "quotation requires a syntax provider")
      let expanded = instantiateQuotation(quotation.templateText, quotation.splices, provider, span, quotationBudget)
      quotationBudget -= expanded.weight
      value = RecipeNode(kind: rnExpression, expression: expanded.expression)
      # Account for repeated splices before later recipe nodes can duplicate them.
      cost = expanded.weight
    of "integer":
      value = RecipeNode(kind: rnExpression,
        expression: Expr(kind: ekInteger, span: span, intValue: item.intField("value")))
    of "boolean":
      let literal = item.field("value")
      if literal.kind != JBool: raise newException(ValueError, "invalid boolean literal")
      value = RecipeNode(kind: rnExpression,
        expression: Expr(kind: ekBoolean, span: span, boolValue: literal.getBool()))
    of "floating":
      let literal = item.field("value")
      if literal.kind != JFloat: raise newException(ValueError, "invalid float literal")
      value = RecipeNode(kind: rnExpression,
        expression: Expr(kind: ekFloat, span: span, floatValue: literal.getFloat()))
    of "string":
      let literal = item.field("value")
      if literal.kind != JString or literal.getStr().len > 65536:
        raise newException(ValueError, "invalid string literal")
      value = RecipeNode(kind: rnExpression,
        expression: Expr(kind: ekString, span: span, stringValue: literal.getStr()))
    of "binary":
      value = RecipeNode(kind: rnExpression, expression: Expr(kind: ekBinary, span: span,
        op: binaryKind(item.stringField("operation")), left: expr("left"), right: expr("right")))
    of "unary":
      let operation = item.stringField("operation")
      if operation notin ["-", "not"]: raise newException(ValueError, "unknown core unary operation")
      value = RecipeNode(kind: rnExpression, expression: Expr(kind: ekUnary, span: span,
        unaryOp: if operation == "-": uoNegate else: uoNot, operand: expr("value")))
    of "call":
      let handle = item.intField("callee")
      let callee = get(handle, rnExpression, cost).expression
      if handle > captures.len.int64 or callee.kind != ekIdentifier:
        raise newException(ValueError, "call must reference a captured identifier")
      var arguments: seq[Expr]
      for arg in item.arrayField("arguments"):
        if arg.kind != JInt: raise newException(ValueError, "invalid call argument handle")
        arguments.add get(arg.getBiggestInt().int64, rnExpression, cost).expression
      value = RecipeNode(kind: rnExpression,
        expression: Expr(kind: ekCall, span: span, callee: callee.name, arguments: arguments))
    of "symbol":
      discard item.stringField("hint")
      let key = "@" & $span.startOffset & ":" & $span.endOffset & ":" & identity & ":" & $nodes.len
      value = RecipeNode(kind: rnSymbol, bindingKey: key)
    of "reference":
      value = RecipeNode(kind: rnExpression,
        expression: Expr(kind: ekIdentifier, span: span, name: symbol("symbol")))
    of "variable":
      value = RecipeNode(kind: rnStatement,
        statement: Stmt(kind: skVar, span: span, name: symbol("symbol"), initializer: expr("initializer")))
    of "assignment":
      let target = expr("target")
      if target.kind notin {ekIdentifier, ekFieldAccess}:
        raise newException(ValueError, "invalid generated assignment target")
      value = RecipeNode(kind: rnStatement,
        statement: Stmt(kind: skAssign, span: span, target: target, assignedValue: expr("value")))
    of "callStatement":
      let call = expr("expression")
      if call.kind notin {ekCall, ekMethodCall}: raise newException(ValueError, "expected call expression")
      value = RecipeNode(kind: rnStatement, statement: Stmt(kind: skCall, span: span, call: call))
    of "returnValue":
      value = RecipeNode(kind: rnStatement, statement: Stmt(kind: skReturn, span: span, value: expr("expression")))
    of "returnVoid":
      value = RecipeNode(kind: rnStatement, statement: Stmt(kind: skReturn, span: span))
    of "functionDeclaration":
      let name = capturedName(item.intField("name"), cost)
      let handle = item.intField("resultType")
      let returns = if handle == 0: FunctionResultRef(kind: frrNone)
        else: FunctionResultRef(kind: frrSingle, typeRef: get(handle, rnType, cost).typeRef)
      value = RecipeNode(kind: rnFunction, fn: FunctionDecl(span: span, name: name,
        result: returns, body: body("body")))
    of "withParameter":
      var fn = get(item.intField("declaration"), rnFunction, cost).fn
      let name = capturedName(item.intField("name"), cost)
      let typ = get(item.intField("type"), rnType, cost).typeRef
      fn.parameters = fn.parameters & @[Parameter(span: span, name: name, typeRef: typ)]
      value = RecipeNode(kind: rnFunction, fn: fn)
    of "withRequire", "withEnsure":
      var fn = get(item.intField("declaration"), rnFunction, cost).fn
      let condition = expr("condition")
      if kind == "withRequire": fn.requires = fn.requires & @[condition]
      else: fn.ensures = fn.ensures & @[condition]
      value = RecipeNode(kind: rnFunction, fn: fn)
    of "classDeclaration":
      value = RecipeNode(kind: rnClass, cls: ClassDecl(span: span, name: capturedName(item.intField("name"), cost)))
    of "withBehavior", "withBehaviorUse":
      var cls = get(item.intField("declaration"), rnClass, cost).cls
      let name = item.stringField("name")
      let tokens = lexAll(name)
      if tokens.len != 2 or tokens[0].kind != tkIdentifier or tokens[0].lexeme != name:
        raise newException(ValueError, "expected behavior identifier")
      if kind == "withBehavior":
        cls.behaviors = cls.behaviors & @[BehaviorDecl(span: span, name: name)]
      else:
        var found = false
        for i in 0 ..< cls.behaviors.len:
          if cls.behaviors[i].name == name:
            cls.behaviors[i].uses = cls.behaviors[i].uses & @[item.stringField("dependency")]
            found = true
        if not found: raise newException(ValueError, "unknown behavior '" & name & "'")
      value = RecipeNode(kind: rnClass, cls: cls)
    of "withField":
      var cls = get(item.intField("declaration"), rnClass, cost).cls
      let name = capturedName(item.intField("name"), cost)
      let typ = get(item.intField("type"), rnType, cost).typeRef
      cls.fields = cls.fields & @[FieldDecl(span: span, name: name, typeRef: typ, behaviorName: item.stringField("behaviorName"))]
      value = RecipeNode(kind: rnClass, cls: cls)
    of "withMethod":
      var cls = get(item.intField("declaration"), rnClass, cost).cls
      var meth = get(item.intField("method"), rnFunction, cost).fn
      meth.behaviorName = item.stringField("behaviorName")
      cls.methods = cls.methods & @[meth]
      value = RecipeNode(kind: rnClass, cls: cls)
    of "withInterface":
      var cls = get(item.intField("declaration"), rnClass, cost).cls
      let typ = get(item.intField("type"), rnType, cost).typeRef
      if typ.isOptional: raise newException(ValueError, "implemented interface cannot be optional")
      cls.implements = cls.implements & @[typ]
      value = RecipeNode(kind: rnClass, cls: cls)
    of "withInvariant":
      var cls = get(item.intField("declaration"), rnClass, cost).cls
      cls.invariants = cls.invariants & @[expr("condition")]
      value = RecipeNode(kind: rnClass, cls: cls)
    of "emptyBlock":
      value = RecipeNode(kind: rnBlock, body: @[])
    of "blockOf":
      value = RecipeNode(kind: rnBlock, body: @[stmt("statement")])
    of "concatBlocks":
      value = RecipeNode(kind: rnBlock, body: body("first") & body("second"))
    of "whileLoop":
      value = RecipeNode(kind: rnStatement,
        statement: Stmt(kind: skWhile, span: span, whileCondition: expr("condition"), body: body("body")))
    of "forLoop":
      let init = stmt("initializer")
      let update = stmt("update")
      if init.kind != skVar or update.kind != skAssign or update.target.kind != ekIdentifier:
        raise newException(ValueError, "generated for loop requires variable initializer and local update")
      value = RecipeNode(kind: rnStatement, statement: Stmt(kind: skFor, span: span,
        forInitializer: init, forCondition: expr("condition"), forUpdate: update, forBody: body("body")))
    of "ifElse":
      value = RecipeNode(kind: rnStatement, statement: Stmt(kind: skIf, span: span,
        condition: expr("condition"), thenBranch: body("then"), elseBranch: body("else")))
    else: raise newException(ValueError, "unsupported syntax recipe node: " & kind)
    value.weight = cost
    value.rawCapture = rawCapture
    value.privateOnly = privateOnly
    value.parameterCaptures = parameterCaptures
    nodes.add value
  let handle = response.intField("result")
  if handle <= 0 or handle > nodes.len.int64: raise newException(ValueError, "invalid syntax result handle")
  result = nodes[int(handle - 1)]
  var budget = 100000
  case result.kind
  of rnExpression:
    if result.privateOnly:
      raise newException(ValueError, "private parameter or call used outside private function body")
    result.expression = materialize(result.expression, budget)
  of rnPrivateHelper, rnPrivateAdapter:
    if not typed: raise newException(ValueError, "unexpected private helper")
    result.helperBody = materialize(result.helperBody, budget)
  of rnScopedAdapter:
    if not typed: raise newException(ValueError, "unexpected scoped adapter")
  of rnType:
    if not typeExpansion: raise newException(ValueError, "unexpected type expansion result")
    result.typeRef = cloneType(result.typeRef)
  of rnStatement: result.statement = materializeStmt(result.statement, budget)
  of rnFunction:
    if not declaration: raise newException(ValueError, "unexpected function declaration result")
    result.fn = materializeFunction(result.fn, budget)
  of rnClass:
    if not declaration: raise newException(ValueError, "unexpected class declaration result")
    result.cls = materializeClass(result.cls, budget)
  else: raise newException(ValueError, "expansion must produce an expression or statement")

## Expose only the immutable operand facts supported by this SDK version.
proc operandFact(operand: Expr): JsonNode =
  case operand.kind
  of ekIdentifier: %*{"kind": "identifier"}
  of ekInteger: %*{"kind": "integer", "value": operand.intValue}
  else: %*{"kind": "opaque"}

## Request a recipe for named expression/block captures. Cache only immutable
## recipes, never compiler AST objects or generated binding identities.
proc requestRecipe(worker: SyntaxWorker, rule: string, captures: seq[GrammarCapture],
    span: SourceSpan, statement: bool, typed: bool = false,
    semantic: seq[TypedOperandFact] = @[], expected: string = "", declaration: bool = false, typeExpansion: bool = false): JsonNode =
  var facts = newJArray()
  for i, capture in captures:
    let fact = if capture.isType: %*{"kind": "type"}
      elif capture.isBlock: %*{"kind": "block"} else: capture.value.operandFact()
    if capture.name.len > 0: fact["capture"] = %capture.name
    if typed:
      if i >= semantic.len: raise newException(ValueError, "missing semantic capture fact")
      fact["semantic"] = %semantic[i]
    facts.add fact
  let request = %*{"kind": "expand", "rule": rule, "operands": facts,
    "statement": statement, "typed": typed, "expectedType": expected, "declaration": declaration, "typeExpansion": typeExpansion,
    "path": span.sourcePath, "start": span.startOffset, "end": span.endOffset}
  let key = $request
  if key in worker.cache: return worker.cache[key]
  result = worker.exchange(request)
  let bytes = key.len + ($result).len
  # Cache immutable recipes only within one session; cap aggregate retention.
  if bytes <= 16 * 1024 * 1024:
    if worker.cacheBytes + bytes > 16 * 1024 * 1024:
      worker.cache.clear()
      worker.cacheBytes = 0
    worker.cache[key] = result
    worker.cacheBytes += bytes

## Create an expression transformer over the generic worker protocol.
proc productionExpansion(worker: SyntaxWorker, rule: string): ProductionExpansion =
  result = proc(operands: seq[Expr], names: seq[string], span: SourceSpan): Expr =
    try:
      var captures: seq[GrammarCapture]
      for i, operand in operands:
        captures.add GrammarCapture(isBlock: false, value: operand,
          name: if i < names.len: names[i] else: "")
      let generated = applyRecipe(worker.requestRecipe(rule, captures, span, false), captures, span, rule, provider = worker.provider)
      if generated.kind != rnExpression: raise newException(ValueError, "expected expression expansion")
      generated.expression
    except CatchableError as error:
      failAt(span, "syntax expansion " & worker.provider & "." & rule & ": " & error.msg)

## Create a typed transformer. Cache key includes all exposed semantic facts
## and expected type, so one generic source invocation may specialize differently.
proc typedProductionExpansion(worker: SyntaxWorker, rule: string): TypedExpansion =
  result = proc(operands: seq[Expr], names: seq[string], facts: seq[TypedOperandFact],
      expected: string, span: SourceSpan): TypedExpansionResult =
    try:
      var captures: seq[GrammarCapture]
      for i, operand in operands:
        captures.add GrammarCapture(isBlock: false, value: operand,
          name: if i < names.len: names[i] else: "")
      let response = worker.requestRecipe(rule, captures, span, false, true, facts, expected)
      let generated = applyRecipe(response, captures, span, rule, true, provider = worker.provider)
      case generated.kind
      of rnExpression:
        TypedExpansionResult(expression: generated.expression)
      of rnScopedAdapter:
        TypedExpansionResult(scopedAdapter: true,
          adapterKey: $(%*{"nodes": response["nodes"], "result": response["result"], "facts": facts}))
      of rnPrivateHelper, rnPrivateAdapter:
        var indices: seq[int]
        for index in generated.parameterCaptures: indices.add index
        indices.sort()
        TypedExpansionResult(expression: generated.helperBody,
          privateHelper: generated.kind == rnPrivateHelper,
          privateAdapter: generated.kind == rnPrivateAdapter,
          adapterKey: $(%*{"nodes": response["nodes"], "result": response["result"], "facts": facts}),
          parameterCaptures: indices)
      else: raise newException(ValueError, "expected typed expression or private helper expansion")
    except CatchableError as error:
      failAt(span, "typed syntax expansion " & worker.provider & "." & rule & ": " & error.msg)

## Create a statement transformer; captured blocks retain original bindings.
proc statementExpansion(worker: SyntaxWorker, rule: string): StatementExpansion =
  result = proc(captures: seq[GrammarCapture], span: SourceSpan): Stmt =
    try:
      let generated = applyRecipe(worker.requestRecipe(rule, captures, span, true), captures, span, rule, provider = worker.provider)
      if generated.kind != rnStatement: raise newException(ValueError, "expected statement expansion")
      generated.statement
    except CatchableError as error:
      failAt(span, "statement expansion " & worker.provider & "." & rule & ": " & error.msg)

## Recheck return-last shape after a typed recipe has inserted captured blocks.
proc validateTypedBlockShape(body: seq[Stmt]) =
  for i, stmt in body:
    if stmt.kind == skReturn and i != body.high:
      failAt(stmt.span, "generated return must end its containing block")
    case stmt.kind
    of skIf:
      validateTypedBlockShape(stmt.thenBranch)
      validateTypedBlockShape(stmt.elseBranch)
    of skWhile: validateTypedBlockShape(stmt.body)
    of skFor: validateTypedBlockShape(stmt.forBody)
    of skExists: validateTypedBlockShape(stmt.existsBody)
    else: discard

## Transform one checked block through a bounded, ordinary statement recipe.
proc typedBlockExpansion(worker: SyntaxWorker, rule, captureName: string): TypedRegionExpansion =
  result = proc(body: seq[Stmt], facts: seq[TypedRegionFact], span: SourceSpan): Stmt =
    try:
      let captures = @[GrammarCapture(name: captureName, isBlock: true, body: body)]
      let request = %*{"kind": "expand", "rule": rule, "operands": [
        {"kind": "block", "capture": captureName}], "statement": true,
        "typed": false, "regionFacts": facts, "path": span.sourcePath,
        "start": span.startOffset, "end": span.endOffset}
      let response = worker.exchange(request)
      let generated = applyRecipe(response, captures, span, rule,
        provider = worker.provider, typedBlock = true)
      # The bounded slice preserves the enclosing lexical scope and cannot
      # introduce a new loop barrier around captured break/continue statements.
      if generated.kind != rnStatement or generated.statement.kind != skIf:
        raise newException(ValueError, "typed block must produce a lexical conditional wrapper")
      validateTypedBlockShape(@[generated.statement])
      generated.statement
    except CatchableError as error:
      failAt(span, "typed block expansion " & worker.provider & "." & rule & ": " & error.msg)

## Generate a declaration only before module qualification and specialization.
proc declarationExpansion(worker: SyntaxWorker, rule: string): DeclarationExpansion =
  result = proc(captures: seq[GrammarCapture], span: SourceSpan): Program =
    try:
      let response = worker.requestRecipe(rule, captures, span, false, declaration = true)
      let generated = applyRecipe(response, captures, span, rule, declaration = true, provider = worker.provider)
      case generated.kind
      of rnFunction: result.functions.add generated.fn
      of rnClass: result.classes.add generated.cls
      else: raise newException(ValueError, "expected a function or class declaration expansion")
    except CatchableError as error:
      failAt(span, "declaration expansion " & worker.provider & "." & rule & ": " & error.msg)

## Expand a pending type form using only validated type recipe handles.
proc typeProductionExpansion(worker: SyntaxWorker, rule: string): TypeExpansion =
  result = proc(types: seq[TypeRef], names: seq[string], span: SourceSpan): TypeRef =
    try:
      var captures: seq[GrammarCapture]
      for i, typ in types:
        captures.add GrammarCapture(name: names[i], isType: true, capturedType: typ)
      let response = worker.requestRecipe(rule, captures, span, false, typeExpansion = true)
      let generated = applyRecipe(response, captures, span, rule,
        provider = worker.provider, typeExpansion = true)
      if generated.kind != rnType: raise newException(ValueError, "expected type expansion")
      generated.typeRef
    except CatchableError as error:
      failAt(span, "type expansion " & worker.provider & "." & rule & ": " & error.msg)

## Operator operands are positional captures using the same expansion protocol.
proc expansion(worker: SyntaxWorker, rule: string): OperatorExpansion =
  let transform = worker.productionExpansion(rule)
  result = proc(operands: seq[Expr], span: SourceSpan): Expr =
    transform(operands, @[], span)

## Namespace extension groups; core names remain reserved across libraries.
proc qualifiedGroup(provider, group: string): string =
  if group in CoreGroups or "." in group: group else: provider & "." & group

## Import groups first, then edges and operator rules; registration order
## cannot silently override another library.
proc registerGroups(registry: OperatorRegistry, provider: string, record: JsonNode) =
  for group in record.arrayField("groups"):
    if group.kind != JString or group.getStr().len == 0 or group.getStr() in CoreGroups or "." in group.getStr():
      raise newException(ValueError, "invalid or reserved extension precedence group")
    registry.addGroup(qualifiedGroup(provider, group.getStr()))

## Validate the remainder of a library's declarative operator registration.
proc registerRules(registry: OperatorRegistry, provider: string, worker: SyntaxWorker) =
  for edge in worker.registration.arrayField("edges"):
    if edge.kind != JArray or edge.len != 2 or edge[0].kind != JString or edge[1].kind != JString:
      raise newException(ValueError, "invalid syntax precedence constraint")
    registry.strongerThan(qualifiedGroup(provider, edge[0].getStr()),
      qualifiedGroup(provider, edge[1].getStr()))
  for rule in worker.registration.arrayField("operators"):
    let identity = rule.stringField("id")
    let fixity = case rule.stringField("fixity")
      of "prefix": fxPrefix
      of "infix": fxInfix
      of "postfix": fxPostfix
      else: raise newException(ValueError, "unknown operator fixity")
    let assoc = rule.intField("assoc")
    if assoc < 0 or assoc > ord(high(Associativity)).int64:
      raise newException(ValueError, "invalid operator associativity")
    registry.addOperator(OperatorRule(identity: provider & "." & identity,
      spelling: rule.stringField("spelling"), fixity: fixity,
      group: qualifiedGroup(provider, rule.stringField("group")),
      associativity: Associativity(assoc), expand: worker.expansion(identity)))

## Region declarations and restrictions are provider-local identities.
proc qualifiedRegion(record: JsonNode, provider: string): string =
  if not record.hasKey("region"): return ""
  let name = record.stringField("region")
  if name.len == 0 or name.len > 128 or name.anyIt(it notin {'a'..'z', 'A'..'Z', '0'..'9', '_'}):
    raise newException(ValueError, "invalid lexical grammar region name")
  provider & "." & name

## Decode a backwards-only declarative pattern arena and install namespaced
## categories and expression productions before sealing the consumer registry.
proc registerProductions(registry: OperatorRegistry, provider: string, worker: SyntaxWorker) =
  var patterns: seq[GrammarPattern]
  for item in worker.registration.arrayField("patterns"):
    if patterns.len >= 4096: raise newException(ValueError, "grammar pattern budget exceeded")
    let kind = case item.stringField("kind")
      of "literal": gpLiteral
      of "expression": gpExpression
      of "identifier": gpIdentifier
      of "block": gpBlock
      of "type": gpType
      of "category": gpCategory
      of "sequence": gpSequence
      of "choice": gpChoice
      of "optional": gpOptional
      of "repeat": gpRepeat
      of "separated": gpSeparated
      of "lookahead": gpLookahead
      else: raise newException(ValueError, "unknown grammar pattern")
    if item["text"].kind != JString or item["text"].getStr().len > 512:
      raise newException(ValueError, "invalid grammar pattern text")
    var text = item["text"].getStr()
    if kind == gpCategory and "." notin text: text = provider & "." & text
    var children: seq[GrammarPattern]
    for child in item.arrayField("children"):
      if child.kind != JInt: raise newException(ValueError, "invalid grammar child handle")
      let handle = child.getBiggestInt().int64
      if handle <= 0 or handle > patterns.len.int64:
        raise newException(ValueError, "invalid grammar child handle")
      children.add patterns[int(handle - 1)]
    patterns.add GrammarPattern(kind: kind, text: text, region: qualifiedRegion(item, provider), children: children)
  ## Resolve a registered category/production root in the completed arena.
  proc root(record: JsonNode): GrammarPattern =
    let handle = record.intField("pattern")
    if handle <= 0 or handle > patterns.len.int64:
      raise newException(ValueError, "invalid grammar root handle")
    patterns[int(handle - 1)]
  for category in worker.registration.arrayField("categories"):
    let name = category.stringField("name")
    if "." in name: raise newException(ValueError, "category declarations must use local names")
    registry.addCategory(provider & "." & name, root(category))
  for item in worker.registration.arrayField("productions"):
    let identity = item.stringField("id")
    case item.stringField("category")
    of "expression":
      let typed = item.field("typed")
      if typed.kind != JBool: raise newException(ValueError, "invalid typed production flag")
      if typed.getBool():
        var rule = ProductionRule(identity: provider & "." & identity,
          pattern: root(item), region: qualifiedRegion(item, provider), typedExpand: worker.typedProductionExpansion(identity))
        if item.hasKey("scope"):
          let scope = item.field("scope")
          rule.scoped = true
          rule.parameterCapture = scope.stringField("parameters")
          rule.bindingCapture = scope.stringField("bindings")
          rule.valueCapture = scope.stringField("values")
          rule.bodyCapture = scope.stringField("body")
        registry.addProduction(rule)
      else:
        registry.addProduction(ProductionRule(identity: provider & "." & identity,
          pattern: root(item), region: qualifiedRegion(item, provider), expand: worker.productionExpansion(identity)))
    of "statement":
      registry.addStatementProduction(StatementProductionRule(identity: provider & "." & identity,
        pattern: root(item), region: qualifiedRegion(item, provider), expand: worker.statementExpansion(identity)))
    of "typedBlock":
      let body = item.stringField("body")
      if body.len == 0 or body.len > 128: raise newException(ValueError, "invalid typed block capture")
      registry.addStatementProduction(StatementProductionRule(identity: provider & "." & identity,
        pattern: root(item), region: qualifiedRegion(item, provider), blockCapture: body,
        typedBlockExpand: worker.typedBlockExpansion(identity, body)))
    of "type":
      registry.addTypeProduction(TypeProductionRule(identity: provider & "." & identity,
        pattern: root(item), expand: worker.typeProductionExpansion(identity)))
    of "declaration":
      registry.addDeclarationProduction(DeclarationProductionRule(identity: provider & "." & identity,
        pattern: root(item), expand: worker.declarationExpansion(identity)))
    else: raise newException(ValueError, "unsupported production category")

## Open an explicitly authorized syntax session. Validate every requested
## provider before executing any of them. Trust is NOT process sandboxing.
proc openSyntaxSession*(project: EidoProject, trusted: seq[string]): SyntaxSession =
  result = SyntaxSession()
  var providers = initTable[string, moduleModel.ModuleSpec]()
  for module in project.modules: providers[module.canonicalName] = module
  for module in project.modules:
    for name in module.syntaxImports:
      if name notin trusted:
        failAt(module.manifestPath, 1, 1, "native syntax extension requires explicit trust: " & name)
      if name notin providers or providers[name].syntaxSources.len == 0:
        failAt(module.manifestPath, 1, 1, "missing syntax provider: " & name)
  try:
    for module in project.modules:
      if module.syntaxImports.len == 0: continue
      let registry = newOperatorRegistry()
      try:
        for name in module.syntaxImports:
          if name notin result.workers:
            result.workers[name] = openWorker(providers[name])
          registry.registerGroups(name, result.workers[name].registration)
        for name in module.syntaxImports:
          registry.registerRules(name, result.workers[name])
          registry.registerProductions(name, result.workers[name])
        registry.seal()
        result.grammars[module.canonicalName] = registry
      except CatchableError as error:
        failAt(module.manifestPath, 1, 1, "syntax registration failed: " & error.msg)
  except:
    result.close()
    raise
