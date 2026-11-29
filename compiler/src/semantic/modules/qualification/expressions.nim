## Rewrites expression-held type/function identities recursively.
proc qualifyExpr(
  source: Expr,
  currentModule: string,
  locals: HashSet[string],
  typeParameters: HashSet[string],
  modules: ModuleRegistry,
  classes: ClassRegistry,
  interfaces: InterfaceRegistry,
  functions: FunctionOwnerRegistry,
  publicSurfaces, adoptedSurfaces, providedSurfaces: SurfaceRegistry,
  imports: ImportRegistry,
  rootModule: string
) =
  if source.isNil:
    return

  case source.kind
  of ekExtension:
    if source.typedExpansion.isNil: failAt(source.span, "unexpanded syntax reached semantic analysis")
    var bodyLocals = locals
    if source.extensionScope.enabled:
      for name in source.extensionScope.parameters: bodyLocals.incl name
      for name in source.extensionScope.captureNames: bodyLocals.incl name
    for i, operand in source.extensionOperands:
      if source.extensionScope.enabled and not source.extensionScope.isScopeValue(i) and
          i != source.extensionScope.bodyIndex: continue
      let scope = if source.extensionScope.enabled and i == source.extensionScope.bodyIndex:
        bodyLocals else: locals
      qualifyExpr(operand, currentModule, scope, typeParameters,
        modules, classes, interfaces, functions, publicSurfaces, adoptedSurfaces,
        providedSurfaces, imports, rootModule)
  of ekIdentifier:
    if source.name notin locals:
      let key = declarationKey(currentModule, source.name)
      if key in functions:
        requireDirectoryAccess(modules, currentModule, key, functions[key].span, source.span)
        source.name = key
  of ekInteger, ekFloat, ekBoolean, ekChar, ekString, ekNone:
    discard

  of ekTypeReference:
    qualifyTypeRef(
      source.referencedTypeRef,
      currentModule,
      typeParameters,
      modules, classes, interfaces,
      publicSurfaces, adoptedSurfaces, providedSurfaces,
      imports,
      rootModule
    )

  of ekCall:
    let localFunction = declarationKey(currentModule, source.callee)
    if source.definitionModule.len > 0:
      let provider = source.definitionModule
      if currentModule notin modules or provider notin modules[currentModule].syntaxImports or provider notin modules:
        failAt(source.span, "definition-site function requires an activated syntax provider")
      let key = declarationKey(provider, declarationLocalName(source.callee))
      if key notin functions or functions[key].moduleName != provider:
        failAt(source.span, "unknown definition-site function '" & key & "'")
      # The provider's root is the definition context for registration recipes.
      # The caller's arguments are still qualified in the caller's scope.
      var definition = source.span
      definition.sourcePath = modules[provider].manifestPath
      requireDirectoryAccess(modules, provider, key, functions[key].span, definition)
      source.callee = key
    elif source.callee notin locals and localFunction in functions:
      requireDirectoryAccess(modules, currentModule, localFunction, functions[localFunction].span, source.span)
      source.callee = localFunction
    for argument in source.arguments:
      qualifyExpr(
        argument, currentModule, locals, typeParameters,
        modules, classes, interfaces, functions,
        publicSurfaces, adoptedSurfaces, providedSurfaces,
        imports,
        rootModule
      )

  of ekConstruct:
    qualifyTypeRef(
      source.constructionTypeRef,
      currentModule,
      typeParameters,
      modules, classes, interfaces,
      publicSurfaces, adoptedSurfaces, providedSurfaces,
      imports,
      rootModule
    )
    for field in source.fields:
      qualifyExpr(
        field.value, currentModule, locals, typeParameters,
        modules, classes, interfaces, functions,
        publicSurfaces, adoptedSurfaces, providedSurfaces,
        imports,
        rootModule
      )

  of ekClassRelation:
    qualifyExpr(
      source.relatedValue, currentModule, locals, typeParameters,
      modules, classes, interfaces, functions,
      publicSurfaces, adoptedSurfaces, providedSurfaces,
      imports,
      rootModule
    )

  of ekFieldAccess:
    let path = nominalPath(source.target)
    let canBeType = path.len > 0 and pathRoot(path) notin locals

    if canBeType:
      let resolved = resolveVisibleNominal(
        path,
        currentModule,
        modules,
        classes,
        interfaces,
        publicSurfaces,
        adoptedSurfaces,
        providedSurfaces,
        imports,
        rootModule,
        source.target.span,
        false
      )
      if resolved.len > 0 and resolved in classes:
        source.target = Expr(
          kind: ekIdentifier,
          span: source.target.span,
          name: resolved
        )
      else:
        qualifyExpr(
          source.target, currentModule, locals, typeParameters,
          modules, classes, interfaces, functions,
          publicSurfaces, adoptedSurfaces, providedSurfaces,
          imports,
          rootModule
        )
    else:
      qualifyExpr(
        source.target, currentModule, locals, typeParameters,
        modules, classes, interfaces, functions,
        publicSurfaces, adoptedSurfaces, providedSurfaces,
        imports,
        rootModule
      )

  of ekMethodCall:
    let path = nominalPath(source.receiver)
    let canBeType =
      path.len > 0 and pathRoot(path) notin locals

    if canBeType:
      let resolved = resolveVisibleNominal(
        path,
        currentModule,
        modules,
        classes,
        interfaces,
        publicSurfaces,
        adoptedSurfaces,
        providedSurfaces,
        imports,
        rootModule,
        source.receiver.span,
        false
      )
      if resolved.len > 0 and resolved in classes:
        source.receiver = Expr(
          kind: ekIdentifier,
          span: source.receiver.span,
          name: resolved
        )
      else:
        qualifyExpr(
          source.receiver, currentModule, locals, typeParameters,
          modules, classes, interfaces, functions,
          publicSurfaces, adoptedSurfaces, providedSurfaces,
          imports,
          rootModule
        )
    else:
      qualifyExpr(
        source.receiver, currentModule, locals, typeParameters,
        modules, classes, interfaces, functions,
        publicSurfaces, adoptedSurfaces, providedSurfaces,
        imports,
        rootModule
      )

    for argument in source.methodArguments:
      qualifyExpr(
        argument, currentModule, locals, typeParameters,
        modules, classes, interfaces, functions,
        publicSurfaces, adoptedSurfaces, providedSurfaces,
        imports,
        rootModule
      )

  of ekUnary:
    qualifyExpr(
      source.operand, currentModule, locals, typeParameters,
      modules, classes, interfaces, functions,
      publicSurfaces, adoptedSurfaces, providedSurfaces,
      imports,
      rootModule
    )

  of ekBinary:
    qualifyExpr(
      source.left, currentModule, locals, typeParameters,
      modules, classes, interfaces, functions,
      publicSurfaces, adoptedSurfaces, providedSurfaces,
      imports,
      rootModule
    )
    qualifyExpr(
      source.right, currentModule, locals, typeParameters,
      modules, classes, interfaces, functions,
      publicSurfaces, adoptedSurfaces, providedSurfaces,
      imports,
      rootModule
    )

