## Parses class declarations containing fields and class-owned functions.
## Static versus instance behavior is inferred later from explicit self dependency.

## Parses one instance field or explicitly class-owned field declaration.
## Int value; is instance state while Int Counter.count = 0; is class state.
proc parseFieldDecl(parser: var Parser, className: string): FieldDecl =
  let typeRef = parser.parseFieldTypeRef()
  let firstName = parser.consume(tkIdentifier, "expected field name")

  if parser.check(tkDot):
    discard parser.advance()
    if firstName.lexeme != className:
      failAt(
        firstName.span,
        "class-owned field must be qualified by '" & className & "'"
      )
    let name = parser.consume(tkIdentifier, "expected class-owned field name")
    discard parser.consume(
      tkEqual,
      "expected '=' after class-owned field name"
    )
    let initializer = parser.parseExpression()
    let semicolon =
      parser.consume(tkSemicolon, "expected ';' after field declaration")
    return FieldDecl(
      span: coverSpan(typeRef.span, semicolon.span),
      name: name.lexeme,
      typeRef: typeRef,
      isClassOwned: true,
      ownerName: className,
      initializer: initializer
    )

  let semicolon =
    parser.consume(tkSemicolon, "expected ';' after field declaration")
  FieldDecl(
    span: coverSpan(typeRef.span, semicolon.span),
    name: firstName.lexeme,
    typeRef: typeRef,
    isClassOwned: false,
    ownerName: "",
    initializer: nil
  )

## User-defined configuration methods are compile-time only; detecting them
## here prevents unresolved LayoutPolicy calls leaking into runtime lowering.
proc containsDirectLayoutSelection(methodDecl: FunctionDecl): bool =
  for stmt in methodDecl.body:
    if stmt.kind != skCall or stmt.call.kind != ekMethodCall:
      continue
    let call = stmt.call
    if call.methodName == "select" and
        call.receiver.kind == ekIdentifier and
        call.receiver.name == "LayoutPolicy":
      return true
  false

## Parses one class declaration. Fields and methods may appear in either order.
proc parseClass*(parser: var Parser): ClassDecl =
  let start = parser.consume(tkClass, "expected 'class'")
  let name = parser.consume(tkIdentifier, "expected class name")

  var typeParameters: seq[astTypeRefs.TypeParameterDecl]
  if parser.check(tkLess):
    discard parser.advance()
    if parser.check(tkGreater):
      failAt(parser.peek.span, "generic class type parameters cannot be empty")

    while true:
      let parameter = parser.consume(
        tkIdentifier,
        "expected generic type parameter name"
      )
      typeParameters.add astTypeRefs.TypeParameterDecl(
        span: parameter.span,
        name: parameter.lexeme
      )

      if parser.check(tkComma):
        discard parser.advance()
        continue

      discard parser.consume(
        tkGreater,
        "expected '>' after generic type parameters"
      )
      break

  var implementedInterfaces: seq[TypeRef]
  if parser.check(tkImplements):
    discard parser.advance()
    while true:
      let interfaceType = parser.parseDeclaredTypeRef()
      if interfaceType.isOptional:
        failAt(interfaceType.span, "implemented interface type cannot be optional")
      implementedInterfaces.add interfaceType

      if not parser.check(tkComma):
        break
      discard parser.advance()

  discard parser.consume(tkLBrace, "expected '{' before class body")

  var fields: seq[FieldDecl]
  var behaviors: seq[BehaviorDecl]
  var invariants: seq[Expr]
  var invariantSeen = false
  var methods: seq[FunctionDecl]
  var layoutConfigMethods: seq[FunctionDecl]
  var representationBody: seq[Stmt]
  while not parser.check(tkRBrace):
    if parser.check(tkEof):
      failAt(parser.peek.span, "expected '}' after class body")

    if parser.check(tkIdentifier) and parser.peek.lexeme == "behavior" and parser.checkNext(tkIdentifier):
      let begin = parser.advance()
      let behaviorName = parser.consume(tkIdentifier, "expected behavior name")
      var dependencies: seq[string]
      if parser.check(tkIdentifier) and parser.peek.lexeme == "uses":
        discard parser.advance()
        while true:
          dependencies.add parser.consume(tkIdentifier, "expected behavior dependency").lexeme
          if not parser.check(tkComma): break
          discard parser.advance()
      discard parser.consume(tkLBrace, "expected '{' before behavior body")
      while not parser.check(tkRBrace):
        if parser.check(tkEof): failAt(parser.peek.span, "unterminated behavior")
        if parser.check(tkIdentifier) and parser.peek.lexeme == "behavior" and parser.checkNext(tkIdentifier):
          failAt(parser.peek.span, "nested behaviors are not supported")
        if parser.check(tkInvariant):
          failAt(parser.peek.span, "invariant belongs to the class, not a behavior")
        if parser.check(tkNative) or (parser.check(tkFunction) and not parser.checkNext(tkLParen)):
          var methodDecl = if parser.check(tkNative): parser.parseNativeFunction()
            else: parser.parseFunction()
          methodDecl.behaviorName = behaviorName.lexeme
          if methodDecl.containsDirectLayoutSelection:
            layoutConfigMethods.add methodDecl
          else:
            methods.add methodDecl
        else:
          var field = parser.parseFieldDecl(name.lexeme)
          field.behaviorName = behaviorName.lexeme
          fields.add field
      let close = parser.consume(tkRBrace, "expected '}' after behavior")
      behaviors.add BehaviorDecl(span: coverSpan(begin.span, close.span),
        name: behaviorName.lexeme, uses: dependencies)
    elif parser.check(tkIdentifier) and parser.peek.lexeme == "representation" and parser.checkNext(tkLBrace):
      if representationBody.len > 0:
        failAt(parser.peek.span, "duplicate representation declaration")
      discard parser.advance()
      discard parser.consume(tkLBrace, "expected representation body")
      while not parser.check(tkRBrace):
        if parser.check(tkEof): failAt(parser.peek.span, "unterminated representation")
        representationBody.add parser.parseStatement()
      discard parser.consume(tkRBrace, "expected representation closing brace")
      if representationBody.len == 0: failAt(name.span, "empty representation declaration")
    elif parser.check(tkInvariant):
      if invariantSeen:
        failAt(parser.peek.span, "class may declare only one invariant section")
      invariantSeen = true
      invariants = parser.parseContractClauses(tkInvariant, "invariant")
    elif parser.check(tkNative):
      methods.add parser.parseNativeFunction()
    elif parser.check(tkFunction) and not parser.checkNext(tkLParen):
      let methodDecl = parser.parseFunction()
      if methodDecl.containsDirectLayoutSelection:
        layoutConfigMethods.add methodDecl
      else:
        methods.add methodDecl
    else:
      fields.add parser.parseFieldDecl(name.lexeme)

  let closeBrace = parser.consume(tkRBrace, "expected '}' after class body")

  for field in fields:
    if field.behaviorName.len == 0: failAt(field.span, "class field must belong to a behavior")
  for meth in methods & layoutConfigMethods:
    if meth.behaviorName.len == 0: failAt(meth.span, "class method must belong to a behavior")

  ClassDecl(
    behaviors: behaviors,
    span: coverSpan(start.span, closeBrace.span),
    name: name.lexeme,
    typeParameters: typeParameters,
    implements: implementedInterfaces,
    fields: fields,
    invariants: invariants,
    methods: methods,
    layoutConfigMethods: layoutConfigMethods,
    representationBody: representationBody
  )
