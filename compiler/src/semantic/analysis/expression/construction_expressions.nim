## Validates named class construction and lowers it to typed HIR.
## Every declared instance field must appear exactly once; class-owned state is not constructed.

## Analyzes one complete class construction expression.
proc analyzeConstruction(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirExpr =
  if not classes.containsClass(expr.constructionTypeRef.name):
    failAt(expr.span, "unknown class '" & expr.constructionTypeRef.name & "'")

  let target = classes.getClass(expr.constructionTypeRef.name)
  if target.representation.kind notin {vrNone, vrComposite}:
    failAt(expr.span, "construct a scalar representation using Convert, Bits or a class-owned factory")
  if isConcreteStorageTypeName(target.name):
    failAt(
      expr.span,
      "Storage values must be acquired through Storage<T>.allocate(...)"
    )

  var suppliedNames: seq[string]
  var fields: seq[hirExpressions.HirConstructionField]

  for sourceField in expr.fields:
    let separator = sourceField.name.find('.')
    let qualifier = if separator >= 0: sourceField.name[0 ..< separator] else: ""
    let memberName = if separator >= 0: sourceField.name[separator + 1 .. ^1] else: sourceField.name
    if memberName in suppliedNames:
      failAt(
        sourceField.span,
        "duplicate construction field '" & sourceField.name & "'"
      )

    var found = false
    var expectedType = etInt
    for declaredField in target.fields:
      if declaredField.name == memberName:
        if declaredField.behaviorName != qualifier:
          failAt(sourceField.span, "construction field must be qualified by behavior '" &
            declaredField.behaviorName & "'")
        found = true
        expectedType = declaredField.typ
        break

    if not found:
      failAt(
        sourceField.span,
        "class '" & target.name & "' has no field '" &
          sourceField.name & "'"
      )

    suppliedNames.add memberName

    let analyzedValue =
      if sourceField.value.kind == astExpressions.ekClassRelation:
        let relationValue = analyzeClassValueRelation(
          sourceField.value,
          locals,
          functions,
          classes
        )
        if expectedType.isOptional and
            relationValue.typ == requiredType(expectedType):
          HirExpr(
            kind: hekOptionalSome,
            span: relationValue.span,
            typ: expectedType,
            optionalValue: relationValue
          )
        elif relationValue.typ != expectedType:
          failAt(
            sourceField.value.span,
            "type mismatch: expected " & expectedType.displayName &
              " but got " & relationValue.typ.displayName
          )
        else:
          relationValue
      else:
        let value = analyzeExprExpected(
          sourceField.value,
          expectedType,
          locals,
          functions,
          classes
        )
        if expectedType.kind == etkClass and
            sourceField.value.kind notin {
              astExpressions.ekConstruct,
              astExpressions.ekCall,
              astExpressions.ekMethodCall,
              astExpressions.ekNone
            }:
          failAt(
            sourceField.value.span,
            "existing class construction field requires explicit copy or ref"
          )
        value

    if expectedType.kind == etkClass and
        isConcreteStorageTypeName(expectedType.className) and
        classifyStorageValue(
          sourceField.value,
          analyzedValue,
          locals,
          functions,
          classes
        ) == svpBorrowed:
      failAt(
        sourceField.value.span,
        "borrowed Storage cannot escape into an owning class field"
      )

    fields.add hirExpressions.HirConstructionField(
      span: sourceField.span,
      sourceName: memberName,
      value: analyzedValue
    )

  for declaredField in target.fields:
    if declaredField.name notin suppliedNames:
      failAt(
        expr.span,
        "construction of '" & target.name &
          "' is missing field '" & declaredField.name & "'"
      )

  HirExpr(
    kind: hekConstruct,
    span: expr.span,
    typ: (if target.representation.kind == vrComposite: definedValueType(target.name, target.representation) else: target.typ),
    constructedTypeName: target.name,
    checkInvariant: target.hasInvariant,
    fields: fields
  )
