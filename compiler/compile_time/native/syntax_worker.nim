## Private, build-machine-only bridge. Trusted native worker, NOT a sandbox.
## File mailbox uses atomic publication and avoids platform-specific pipe waits.
from eido_native_concurrency import eido_native_method_StringRuntime_lockAllocations,
  eido_native_method_StringRuntime_unlockAllocations
export eido_native_method_StringRuntime_lockAllocations,
  eido_native_method_StringRuntime_unlockAllocations

import std/[json, os]
var request: JsonNode
var groups, edges, operators, expressions, patterns, categories, productions: JsonNode
var directory: string
var active = false
const HandleStride = 8192'i64

## Publish SDK validation failures as protocol diagnostics, separately from
## process output. A failed request terminates its worker; state cannot leak.
proc failSdk(message: string) {.noreturn.} =
  if not request.isNil and request.kind == JObject and request.hasKey("request") and
      directory.len > 0:
    let envelope = %*{"version": 1, "request": request["request"], "error": message}
    let temporary = directory / "response.tmp"
    writeFile(temporary, $envelope)
    moveFile(temporary, directory / "response.json")
    quit(1)
  raise newException(ValueError, message)

# Encode the request generation into every SDK handle; the wire format still
# uses compact backwards-only indices.
proc handleFor(index: int64): int64 =
  request["request"].getBiggestInt().int64 * HandleStride + index

proc indexFor(handle: int64, count: int, label: string): int64 =
  if handle <= 0 or handle div HandleStride != request["request"].getBiggestInt().int64:
    failSdk("stale or invalid " & label & " handle")
  result = handle mod HandleStride
  if result <= 0 or result > count.int64:
    failSdk("invalid " & label & " handle")

proc requireRequest(registration: bool) =
  if not active or (request["kind"].getStr() == "register") != registration:
    failSdk("syntax SDK operation outside requested phase")

proc eido_native_method_MacroHost_next*(): bool =
  if active: failSdk("unfinished syntax worker request")
  if directory.len == 0:
    let args = commandLineParams()
    if args.len != 1: failSdk("syntax worker requires mailbox")
    directory = args[0]
  let path = directory / "request.json"
  while not fileExists(path):
    if fileExists(directory / "stop"): return false
    sleep(1)
  if getFileSize(path) > 4 * 1024 * 1024:
    failSdk("syntax request exceeds size limit")
  request = parseFile(path)
  removeFile(path)
  if request["version"].getInt() != 1:
    failSdk("unsupported syntax protocol version")
  groups = newJArray(); edges = newJArray(); operators = newJArray()
  expressions = newJArray()
  patterns = newJArray(); categories = newJArray(); productions = newJArray()
  if request["kind"].getStr() == "expand":
    if request["operands"].len > 4096: failSdk("operand budget exceeded")
    for operand in request["operands"]: expressions.add operand
  active = true
  true

proc eido_native_method_MacroHost_registration*(): bool =
  active and request["kind"].getStr() == "register"

proc eido_native_method_MacroHost_expanding*(identity: string): bool =
  active and request["kind"].getStr() == "expand" and request["rule"].getStr() == identity

proc publish(payload: JsonNode) =
  payload["version"] = %1
  payload["request"] = request["request"]
  let response = $payload
  if response.len > 4 * 1024 * 1024:
    failSdk("syntax response exceeds size limit")
  let temp = directory / "response.tmp"
  writeFile(temp, response)
  moveFile(temp, directory / "response.json")
  active = false

## An extension may deliberately reject a request with a bounded diagnostic.
## Example: a grammar library can explain an unsupported operand combination.
proc eido_native_method_MacroHost_reject*(message: string) =
  if not active: failSdk("syntax rejection outside active request")
  if message.len == 0 or message.len > 4096:
    failSdk("syntax rejection requires a nonempty message of at most 4096 bytes")
  failSdk(message)

proc eido_native_method_MacroHost_finishRegistration*() =
  requireRequest(true)
  publish(%*{"groups": groups, "edges": edges, "operators": operators,
    "patterns": patterns, "categories": categories, "productions": productions})

proc eido_native_method_MacroHost_finishExpansion*(expression: int64) =
  requireRequest(false)
  let resultIndex = indexFor(expression, expressions.len, "result")
  let start = request["operands"].len
  var recipe = newJArray()
  for i in start ..< expressions.len: recipe.add expressions[i]
  publish(%*{"nodes": recipe, "result": resultIndex})

proc eido_native_method_Grammar_group*(name: string) =
  requireRequest(true)
  groups.add %name

proc eido_native_method_Grammar_strongerThan*(stronger, weaker: string) =
  requireRequest(true)
  edges.add %*[stronger, weaker]

proc addOperator(identity, spelling, group, fixity: string, assoc: int64) =
  requireRequest(true)
  operators.add %*{"id": identity, "spelling": spelling, "group": group,
                   "fixity": fixity, "assoc": assoc}

proc eido_native_method_Grammar_prefix*(identity, spelling, group: string) =
  addOperator(identity, spelling, group, "prefix", 0)

proc eido_native_method_Grammar_postfix*(identity, spelling, group: string) =
  addOperator(identity, spelling, group, "postfix", 0)

proc eido_native_method_Grammar_infix*(identity, spelling, group: string, assoc: int64) =
  addOperator(identity, spelling, group, "infix", assoc)

proc nodeIndex(handle: int64): int64 =
  requireRequest(false)
  indexFor(handle, expressions.len, "syntax")

proc node(handle: int64): JsonNode =
  expressions[int(nodeIndex(handle) - 1)]

proc appendNode(value: JsonNode): int64 =
  requireRequest(false)
  if expressions.len >= 4096: failSdk("syntax node budget exceeded")
  expressions.add value
  handleFor(expressions.len.int64)

proc eido_native_method_Syntax_operandCount*(): int64 =
  requireRequest(false)
  request["operands"].len.int64

proc eido_native_method_Syntax_operand*(index: int64): int64 =
  if index < 0 or index >= eido_native_method_Syntax_operandCount():
    failSdk("invalid syntax operand index")
  handleFor(index + 1)

proc eido_native_method_Syntax_isIdentifier*(expression: int64): bool =
  node(expression)["kind"].getStr() == "identifier"

proc eido_native_method_Syntax_isInteger*(expression: int64): bool =
  node(expression)["kind"].getStr() == "integer"

proc eido_native_method_Syntax_integerValue*(expression: int64): int64 =
  if not eido_native_method_Syntax_isInteger(expression):
    failSdk("syntax expression is not integer literal")
  node(expression)["value"].getBiggestInt().int64

proc eido_native_method_Syntax_integer*(value: int64): int64 =
  appendNode(%*{"kind": "integer", "value": value})

proc eido_native_method_Syntax_boolean*(value: bool): int64 =
  appendNode(%*{"kind": "boolean", "value": value})

proc eido_native_method_Syntax_floating*(value: float64): int64 =
  appendNode(%*{"kind": "floating", "value": value})

proc eido_native_method_Syntax_stringLiteral*(value: string): int64 =
  appendNode(%*{"kind": "string", "value": value})

proc eido_native_method_Syntax_binary*(operation: string, left, right: int64): int64 =
  discard node(left); discard node(right)
  appendNode(%*{"kind": "binary", "operation": operation, "left": nodeIndex(left), "right": nodeIndex(right)})

proc eido_native_method_Syntax_unary*(operation: string, value: int64): int64 =
  discard node(value)
  appendNode(%*{"kind": "unary", "operation": operation, "value": nodeIndex(value)})

proc eido_native_method_Syntax_call*(callee: int64): int64 =
  if not eido_native_method_Syntax_isIdentifier(callee):
    failSdk("syntax call requires captured identifier")
  appendNode(%*{"kind": "call", "callee": nodeIndex(callee), "arguments": newJArray()})

proc eido_native_method_Syntax_argument*(call, expression: int64) =
  let target = node(call)
  discard node(expression)
  if nodeIndex(call) <= eido_native_method_Syntax_operandCount() or target["kind"].getStr() notin ["call", "helperCall", "definitionCall"] or
      nodeIndex(expression) >= nodeIndex(call):
    failSdk("call arguments must be earlier constructed handles")
  target["arguments"].add %nodeIndex(expression)


# Rule builders use backwards-only handles in a bounded registration arena.
proc patternIndex(handle: int64): int64 =
  requireRequest(true)
  indexFor(handle, patterns.len, "grammar")

proc pattern(kind, text: string, children: openArray[int64]): int64 =
  requireRequest(true)
  if patterns.len >= 4096: failSdk("grammar pattern budget exceeded")
  var indices: seq[int64]
  for child in children: indices.add patternIndex(child)
  patterns.add %*{"kind": kind, "text": text, "children": indices}
  handleFor(patterns.len.int64)

proc eido_native_method_Grammar_literal*(spelling: string): int64 =
  pattern("literal", spelling, [])

proc eido_native_method_Grammar_expression*(captureName: string): int64 =
  pattern("expression", captureName, [])

proc eido_native_method_Grammar_identifier*(captureName: string): int64 =
  pattern("identifier", captureName, [])

proc eido_native_method_Grammar_block*(captureName: string): int64 =
  pattern("block", captureName, [])

## Capture a block with provider-local grammar activation.
proc eido_native_method_Grammar_regionBlock*(captureName, regionName: string): int64 =
  if regionName.len == 0: failSdk("empty grammar region name")
  result = pattern("block", captureName, [])
  patterns[int(patternIndex(result) - 1)]["region"] = %regionName

## Restrict existing expression and statement production kinds lexically.
proc eido_native_method_Grammar_regionProduction*(regionName, identity: string, child: int64) =
  productions.add %*{"id": identity, "pattern": patternIndex(child),
    "category": "expression", "typed": false, "region": regionName}

proc eido_native_method_Grammar_typedRegionProduction*(regionName, identity: string, child: int64) =
  productions.add %*{"id": identity, "pattern": patternIndex(child),
    "category": "expression", "typed": true, "region": regionName}

proc eido_native_method_Grammar_regionStatementProduction*(regionName, identity: string, child: int64) =
  productions.add %*{"id": identity, "pattern": patternIndex(child),
    "category": "statement", "typed": false, "region": regionName}

proc eido_native_method_Grammar_typeReference*(captureName: string): int64 =
  pattern("type", captureName, [])

proc eido_native_method_Grammar_category*(name: string): int64 =
  pattern("category", name, [])

proc eido_native_method_Grammar_sequence*(first, second: int64): int64 =
  pattern("sequence", "", [first, second])

proc eido_native_method_Grammar_choice*(first, second: int64): int64 =
  pattern("choice", "", [first, second])

proc eido_native_method_Grammar_optional*(child: int64): int64 =
  pattern("optional", "", [child])

proc eido_native_method_Grammar_repeat*(child: int64): int64 =
  pattern("repeat", "", [child])

proc eido_native_method_Grammar_separated*(item, separator: int64): int64 =
  pattern("separated", "", [item, separator])

proc eido_native_method_Grammar_lookahead*(child: int64): int64 =
  pattern("lookahead", "", [child])

proc eido_native_method_Grammar_defineCategory*(name: string, child: int64) =
  categories.add %*{"name": name, "pattern": patternIndex(child)}

proc eido_native_method_Grammar_production*(identity: string, child: int64) =
  productions.add %*{"id": identity, "pattern": patternIndex(child), "category": "expression", "typed": false}

proc eido_native_method_Grammar_typedProduction*(identity: string, child: int64) =
  productions.add %*{"id": identity, "pattern": patternIndex(child),
    "category": "expression", "typed": true}

proc eido_native_method_Grammar_scopedProduction*(identity: string, child: int64,
    parameters, bindings, values, body: string) =
  productions.add %*{"id": identity, "pattern": patternIndex(child),
    "category": "expression", "typed": true, "scope": {
      "parameters": parameters, "bindings": bindings, "values": values, "body": body}}

proc eido_native_method_Grammar_statementProduction*(identity: string, child: int64) =
  productions.add %*{"id": identity, "pattern": patternIndex(child), "category": "statement", "typed": false}

## Register a checked region with a single ordinary block projection.
proc eido_native_method_Grammar_typedBlockProduction*(identity: string, child: int64, bodyCapture: string) =
  if bodyCapture.len == 0: failSdk("typed block requires a capture name")
  productions.add %*{"id": identity, "pattern": patternIndex(child),
    "category": "typedBlock", "body": bodyCapture}

proc eido_native_method_Grammar_declarationProduction*(identity: string, child: int64) =
  productions.add %*{"id": identity, "pattern": patternIndex(child), "category": "declaration", "typed": false}

proc eido_native_method_Syntax_captureCount*(name: string): int64 =
  requireRequest(false)
  for operand in request["operands"]:
    if operand.hasKey("capture") and operand["capture"].getStr() == name:
      inc result

proc eido_native_method_Syntax_captureAt*(name: string, index: int64): int64 =
  requireRequest(false)
  if index < 0: failSdk("invalid capture index")
  var current = 0'i64
  for i in 0 ..< request["operands"].len:
    let operand = request["operands"][i]
    if operand.hasKey("capture") and operand["capture"].getStr() == name:
      if current == index: return handleFor(int64(i + 1))
      inc current
  failSdk("unknown capture or index")

proc eido_native_method_MacroHost_finishStatementExpansion*(statement: int64) =
  eido_native_method_MacroHost_finishExpansion(statement)

proc eido_native_method_Syntax_freshSymbol*(hint: string): int64 =
  appendNode(%*{"kind": "symbol", "hint": hint})

proc eido_native_method_Syntax_reference*(symbol: int64): int64 =
  discard node(symbol)
  appendNode(%*{"kind": "reference", "symbol": nodeIndex(symbol)})

proc eido_native_method_Syntax_variable*(symbol, initializer: int64): int64 =
  discard node(symbol); discard node(initializer)
  appendNode(%*{"kind": "variable", "symbol": nodeIndex(symbol), "initializer": nodeIndex(initializer)})

proc eido_native_method_Syntax_assignment*(target, value: int64): int64 =
  discard node(target); discard node(value)
  appendNode(%*{"kind": "assignment", "target": nodeIndex(target), "value": nodeIndex(value)})

proc eido_native_method_Syntax_callStatement*(expression: int64): int64 =
  discard node(expression)
  appendNode(%*{"kind": "callStatement", "expression": nodeIndex(expression)})

proc eido_native_method_Syntax_emptyBlock*(): int64 =
  appendNode(%*{"kind": "emptyBlock"})

proc eido_native_method_Syntax_blockOf*(statement: int64): int64 =
  discard node(statement)
  appendNode(%*{"kind": "blockOf", "statement": nodeIndex(statement)})

proc eido_native_method_Syntax_concatBlocks*(first, second: int64): int64 =
  discard node(first); discard node(second)
  appendNode(%*{"kind": "concatBlocks", "first": nodeIndex(first), "second": nodeIndex(second)})

proc eido_native_method_Syntax_whileLoop*(condition, body: int64): int64 =
  discard node(condition); discard node(body)
  appendNode(%*{"kind": "whileLoop", "condition": nodeIndex(condition), "body": nodeIndex(body)})

proc eido_native_method_Syntax_forLoop*(initializer, condition, update, body: int64): int64 =
  discard node(initializer); discard node(condition); discard node(update); discard node(body)
  appendNode(%*{"kind": "forLoop", "initializer": nodeIndex(initializer), "condition": nodeIndex(condition),
    "update": nodeIndex(update), "body": nodeIndex(body)})

proc eido_native_method_Syntax_ifElse*(condition, thenBody, elseBody: int64): int64 =
  discard node(condition); discard node(thenBody); discard node(elseBody)
  appendNode(%*{"kind": "ifElse", "condition": nodeIndex(condition), "then": nodeIndex(thenBody), "else": nodeIndex(elseBody)})

# Semantic queries are only permitted during typed requests, on original
# capture handles; generated recipe nodes have no inferred type yet.
proc semanticFact(handle: int64): JsonNode =
  requireRequest(false)
  if not request.hasKey("typed") or not request["typed"].getBool():
    failSdk("semantic queries require typed expansion")
  let index = nodeIndex(handle)
  if index > request["operands"].len.int64:
    failSdk("semantic query requires an original capture")
  request["operands"][int(index - 1)]["semantic"]

proc eido_native_method_Semantic_expectedType*(): string =
  requireRequest(false)
  if not request.hasKey("typed") or not request["typed"].getBool():
    failSdk("semantic queries require typed expansion")
  request["expectedType"].getStr()

proc eido_native_method_Semantic_typeName*(handle: int64): string =
  semanticFact(handle)["typeName"].getStr()

proc eido_native_method_Semantic_typeKind*(handle: int64): string =
  semanticFact(handle)["typeKind"].getStr()

proc eido_native_method_Semantic_isOptional*(handle: int64): bool =
  semanticFact(handle)["optional"].getBool()

proc eido_native_method_Semantic_bindingKind*(handle: int64): string =
  semanticFact(handle)["bindingKind"].getStr()

proc eido_native_method_Semantic_isCall*(handle: int64): bool =
  semanticFact(handle)["callableKind"].getStr().len > 0

proc callableFact(handle: int64): JsonNode =
  result = semanticFact(handle)
  if result["callableKind"].getStr().len == 0:
    failSdk("capture is not a callable invocation")

proc eido_native_method_Semantic_callableName*(handle: int64): string =
  callableFact(handle)["callableName"].getStr()

proc eido_native_method_Semantic_callableKind*(handle: int64): string =
  callableFact(handle)["callableKind"].getStr()

proc eido_native_method_Semantic_ownerType*(handle: int64): string =
  callableFact(handle)["ownerType"].getStr()

## Returns the number of checked arguments in the captured invocation.
proc eido_native_method_Semantic_argumentCount*(handle: int64): int64 =
  callableFact(handle)["argumentCaptures"].len.int64

## Exposes a checked child capture through the same request-scoped handle arena.
proc eido_native_method_Semantic_argument*(handle, index: int64): int64 =
  let arguments = callableFact(handle)["argumentCaptures"]
  if index < 0 or index >= arguments.len.int64:
    failSdk("invalid callable argument index")
  handleFor(arguments[int(index)].getInt().int64 + 1)

proc eido_native_method_Semantic_parameterCount*(handle: int64): int64 =
  callableFact(handle)["parameterTypes"].len.int64

proc eido_native_method_Semantic_parameterType*(handle, index: int64): string =
  let parameters = callableFact(handle)["parameterTypes"]
  if index < 0 or index >= parameters.len.int64:
    failSdk("invalid callable parameter index")
  parameters[int(index)].getStr()

proc eido_native_method_Semantic_returnType*(handle: int64): string =
  callableFact(handle)["returnType"].getStr()

proc eido_native_method_Semantic_isNative*(handle: int64): bool =
  callableFact(handle)["native"].getBool()


proc eido_native_method_Semantic_fieldCount*(handle: int64): int64 =
  semanticFact(handle)["fields"].len.int64

proc fieldFact(handle, index: int64): JsonNode =
  let fields = semanticFact(handle)["fields"]
  if index < 0 or index >= fields.len.int64:
    failSdk("invalid reflected field index")
  fields[int(index)]

proc eido_native_method_Semantic_fieldName*(handle, index: int64): string =
  fieldFact(handle, index)["name"].getStr()

proc eido_native_method_Semantic_fieldType*(handle, index: int64): string =
  fieldFact(handle, index)["typeName"].getStr()

proc eido_native_method_MacroHost_finishDeclarationExpansion*(declaration: int64) =
  requireRequest(false)
  if not request["declaration"].getBool():
    failSdk("declaration result requires declaration expansion")
  eido_native_method_MacroHost_finishExpansion(declaration)

proc eido_native_method_Syntax_returnValue*(expression: int64): int64 =
  appendNode(%*{"kind": "returnValue", "expression": nodeIndex(expression)})

proc eido_native_method_Syntax_returnVoid*(): int64 =
  appendNode(%*{"kind": "returnVoid"})

proc eido_native_method_Syntax_functionDeclaration*(name, resultType, body: int64): int64 =
  let typ = if resultType == 0: 0'i64 else: nodeIndex(resultType)
  appendNode(%*{"kind": "functionDeclaration", "name": nodeIndex(name),
    "resultType": typ, "body": nodeIndex(body)})

proc eido_native_method_Syntax_withParameter*(declaration, name, typ: int64): int64 =
  appendNode(%*{"kind": "withParameter", "declaration": nodeIndex(declaration),
    "name": nodeIndex(name), "type": nodeIndex(typ)})

proc eido_native_method_Syntax_withRequire*(declaration, condition: int64): int64 =
  appendNode(%*{"kind": "withRequire", "declaration": nodeIndex(declaration),
    "condition": nodeIndex(condition)})

proc eido_native_method_Syntax_withEnsure*(declaration, condition: int64): int64 =
  appendNode(%*{"kind": "withEnsure", "declaration": nodeIndex(declaration),
    "condition": nodeIndex(condition)})

proc eido_native_method_Syntax_classDeclaration*(name: int64): int64 =
  appendNode(%*{"kind": "classDeclaration", "name": nodeIndex(name)})

proc eido_native_method_Syntax_withBehavior*(declaration: int64, name: string): int64 =
  appendNode(%*{"kind": "withBehavior", "declaration": nodeIndex(declaration), "name": name})

proc eido_native_method_Syntax_withBehaviorUse*(declaration: int64, name, dependency: string): int64 =
  appendNode(%*{"kind": "withBehaviorUse", "declaration": nodeIndex(declaration), "name": name, "dependency": dependency})

proc eido_native_method_Syntax_withField*(declaration: int64, behaviorName: string, name, typ: int64): int64 =
  appendNode(%*{"kind": "withField", "declaration": nodeIndex(declaration),
    "behaviorName": behaviorName, "name": nodeIndex(name), "type": nodeIndex(typ)})

proc eido_native_method_Syntax_withMethod*(declaration: int64, behaviorName: string, meth: int64): int64 =
  appendNode(%*{"kind": "withMethod", "declaration": nodeIndex(declaration), "behaviorName": behaviorName, "method": nodeIndex(meth)})

proc eido_native_method_Syntax_withInterface*(declaration, typ: int64): int64 =
  appendNode(%*{"kind": "withInterface", "declaration": nodeIndex(declaration), "type": nodeIndex(typ)})

proc eido_native_method_Syntax_withInvariant*(declaration, condition: int64): int64 =
  appendNode(%*{"kind": "withInvariant", "declaration": nodeIndex(declaration),
    "condition": nodeIndex(condition)})


proc eido_native_method_Syntax_helperParameter*(capture: int64): int64 =
  discard semanticFact(capture)
  appendNode(%*{"kind": "helperParameter", "capture": nodeIndex(capture)})

proc eido_native_method_Syntax_privateFunction*(expression: int64): int64 =
  requireRequest(false)
  if not request.hasKey("typed") or not request["typed"].getBool():
    failSdk("private function generation requires typed expansion")
  appendNode(%*{"kind": "privateFunction", "expression": nodeIndex(expression)})

proc eido_native_method_Syntax_helperCall*(capture: int64): int64 =
  let fact = semanticFact(capture)
  if fact["callableKind"].getStr() != "function":
    failSdk("helperCall requires a resolved top-level call capture")
  appendNode(%*{"kind": "helperCall", "capture": nodeIndex(capture), "arguments": newJArray()})


## Binds every original argument once in source order, then invokes its checked
## top-level target from an ordinary private helper or interface adapter.
proc eido_native_method_Syntax_capturedCall*(capture: int64): int64 =
  let count = eido_native_method_Semantic_argumentCount(capture)
  var parameters: seq[int64]
  for index in 0'i64 ..< count:
    parameters.add eido_native_method_Syntax_helperParameter(
      eido_native_method_Semantic_argument(capture, index))
  result = eido_native_method_Syntax_helperCall(capture)
  for parameter in parameters:
    eido_native_method_Syntax_argument(result, parameter)

proc eido_native_method_Syntax_adapterArgument*(index: int64): int64 =
  requireRequest(false)
  if not request["typed"].getBool() or index < 0 or index >= 4096:
    failSdk("invalid private adapter argument")
  appendNode(%*{"kind": "adapterArgument", "index": index})

proc eido_native_method_Syntax_privateAdapter*(expression: int64): int64 =
  requireRequest(false)
  if not request["typed"].getBool():
    failSdk("private adapter requires typed expansion")
  appendNode(%*{"kind": "privateAdapter", "expression": nodeIndex(expression)})


proc eido_native_method_Syntax_adapterResult*(): int64 =
  requireRequest(false)
  if not request.hasKey("typed") or not request["typed"].getBool():
    failSdk("adapter result construction requires typed expansion")
  appendNode(%*{"kind": "adapterResult"})

proc eido_native_method_Syntax_withResultField*(construction: int64, name: string, value: int64): int64 =
  requireRequest(false)
  if not request.hasKey("typed") or not request["typed"].getBool():
    failSdk("adapter result construction requires typed expansion")
  appendNode(%*{"kind": "withResultField", "construction": nodeIndex(construction),
    "name": name, "value": nodeIndex(value)})

proc eido_native_method_Syntax_scopedAdapter*(): int64 =
  requireRequest(false)
  if not request.hasKey("typed") or not request["typed"].getBool():
    failSdk("scoped adapter requires typed expansion")
  appendNode(%*{"kind": "scopedAdapter"})

proc requireUntyped() =
  requireRequest(false)
  if request.hasKey("typed") and request["typed"].getBool():
    failSdk("definition-site quotation requires untyped expansion")

proc eido_native_method_Syntax_definitionCall*(name: string): int64 =
  requireUntyped()
  appendNode(%*{"kind": "definitionCall", "name": name, "arguments": newJArray()})

proc eido_native_method_Syntax_quoteExpression*(templateText: string): int64 =
  requireUntyped()
  appendNode(%*{"kind": "quotation", "text": templateText})

proc eido_native_method_Syntax_withSplice*(quotation: int64, name: string, expression: int64): int64 =
  requireUntyped()
  appendNode(%*{"kind": "quoteSplice", "quotation": nodeIndex(quotation),
    "name": name, "expression": nodeIndex(expression)})

proc eido_native_method_Syntax_instantiateQuote*(quotation: int64): int64 =
  requireUntyped()
  appendNode(%*{"kind": "instantiateQuote", "quotation": nodeIndex(quotation)})

proc eido_native_method_Grammar_typeProduction*(identity: string, child: int64) =
  productions.add %*{"id": identity, "pattern": patternIndex(child), "category": "type", "typed": false}

proc eido_native_method_Syntax_optionalType*(typ: int64): int64 =
  requireUntyped()
  appendNode(%*{"kind": "optionalType", "type": nodeIndex(typ)})

proc eido_native_method_Syntax_typeArgument*(base, argumentType: int64): int64 =
  requireUntyped()
  appendNode(%*{"kind": "typeArgument", "base": nodeIndex(base), "type": nodeIndex(argumentType)})

proc eido_native_method_Syntax_functionType*(): int64 =
  requireUntyped()
  appendNode(%*{"kind": "functionType"})

proc eido_native_method_Syntax_functionParameter*(signature, parameterType: int64): int64 =
  requireUntyped()
  appendNode(%*{"kind": "functionParameter", "signature": nodeIndex(signature), "type": nodeIndex(parameterType)})

proc eido_native_method_Syntax_functionResult*(signature, resultType: int64): int64 =
  requireUntyped()
  appendNode(%*{"kind": "functionResult", "signature": nodeIndex(signature), "type": nodeIndex(resultType)})

proc eido_native_method_MacroHost_finishTypeExpansion*(typ: int64) =
  requireUntyped()
  if not request["typeExpansion"].getBool(): failSdk("type result requires type expansion")
  eido_native_method_MacroHost_finishExpansion(typ)


# Region fact handles use the upper half of the existing request index space,
# disjoint from AST recipe handles. Binding tokens are equality-only negatives.
proc regionFactIndex(handle: int64): int =
  requireRequest(false)
  if not request.hasKey("regionFacts"): failSdk("region query outside typed block expansion")
  if handle mod HandleStride <= 4096: failSdk("invalid typed region node handle")
  int(indexFor(handle - 4096, request["regionFacts"].len, "region node") - 1)

proc regionFact(handle: int64): JsonNode =
  request["regionFacts"][regionFactIndex(handle)]

proc eido_native_method_Semantic_regionRoot*(): int64 =
  requireRequest(false)
  if not request.hasKey("regionFacts") or request["regionFacts"].len == 0:
    failSdk("region query outside typed block expansion")
  handleFor(4097)

proc eido_native_method_Semantic_regionKind*(handle: int64): string =
  regionFact(handle)["kind"].getStr()

proc eido_native_method_Semantic_regionRole*(handle: int64): string =
  regionFact(handle)["role"].getStr()

proc eido_native_method_Semantic_regionType*(handle: int64): string =
  regionFact(handle)["typeName"].getStr()

proc eido_native_method_Semantic_regionCallable*(handle: int64): string =
  regionFact(handle)["callableName"].getStr()

proc eido_native_method_Semantic_regionBinding*(handle: int64): int64 =
  let binding = regionFact(handle)["binding"].getBiggestInt().int64
  if binding == 0: return 0
  -handleFor(binding)

proc eido_native_method_Semantic_regionChildCount*(handle: int64): int64 =
  regionFact(handle)["children"].len.int64

proc eido_native_method_Semantic_regionChildAt*(handle, index: int64): int64 =
  let children = regionFact(handle)["children"]
  if index < 0 or index >= children.len.int64: failSdk("invalid region child index")
  handleFor(4096 + children[int(index)].getBiggestInt().int64)
