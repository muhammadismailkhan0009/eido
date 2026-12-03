## Coordinates expression semantic analysis while semantic families live in focused modules.
## Example: `not count < 10 and ready` dispatches through comparison and Boolean analyzers.

import std/[sets, sha1]
import ../../source/span
import ../../diagnostics/errors
import ../../frontend/ast/expressions as astExpressions
import ../../frontend/ast/declarations as astDeclarations
import ../../frontend/ast/statements as astStatements
import ../../hir/expressions as hirExpressions
import ../../hir/declarations
import ../../hir/statements
import ../../types/model
import ../../types/function_result
import ../../types/method_kind
import ../../types/[storage, numeric]
import ../symbols/model
import ../symbols/ids
import ../symbols/functions
import ../symbols/nominals
import ../symbols/scope
import optional_paths
import storage_value_provenance

## Resolves names and types in an AST expression and produces HIR.
## Example: source `a + 5` becomes a typed binary HIR node referencing `a` by LocalId.
proc analyzeExpr*(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirExpr

## Analyzes an expression against an expected semantic type.
## Example: literal `7` becomes Byte for a Byte parameter while a String argument remains String.
proc analyzeExprExpected*(
  expr: astExpressions.Expr,
  expected: EidoType,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirExpr

## Forward declaration used by the expected-type analyzer.
proc analyzeTypedExtension(expr: astExpressions.Expr, expected: EidoType, hasExpected: bool,
    locals: LocalScope, functions: FunctionSymbols, classes: NominalSymbols): HirExpr

include expression/literal_expressions
include expression/expected_types
include expression/identifier_expressions
include expression/call_expressions
include expression/class_value_relations
include expression/construction_expressions
include expression/field_access_expressions
include expression/method_call_expressions
## Bind a custom operator to a checked, statically resolved class method.
proc customValueOperator(expr: astExpressions.Expr, symbol: string,
    arguments: seq[hirExpressions.HirExpr], classes: NominalSymbols): HirExpr =
  let typ = arguments[0].typ
  if not typ.isDefinedValue or typ.isOptional: return nil
  for binding in typ.representation.operations:
    if binding.symbol == symbol and binding.arity == arguments.len:
      let owner = classes.getClass(typ.valueName)
      let meth = owner.getMethod(binding.methodName)
      return HirExpr(kind: hekMethodCall, span: expr.span, typ: meth.result.typ,
        methodCall: HirMethodCall(span: expr.span, dispatchKind: hmdClass,
          kind: mkStatic, methodId: meth.id, methodName: meth.name,
          isNative: false, ownerType: owner.typ, arguments: arguments,
          result: meth.result))
  nil

include expression/unary_negation
include expression/arithmetic_operators
include expression/comparison_operators
include expression/boolean_operators
include expression/typed_expansion

## Resolves names/types and delegates each expression family to its semantic owner.
## Example: literals, calls, unary operators, comparisons, and Boolean operators use focused analyzers.
proc analyzeExpr*(
  expr: astExpressions.Expr,
  locals: LocalScope,
  functions: FunctionSymbols,
  classes: NominalSymbols
): hirExpressions.HirExpr =
  case expr.kind
  of ekExtension:
    analyzeTypedExtension(expr, etInt, false, locals, functions, classes)
  of astExpressions.ekInteger,
      astExpressions.ekFloat,
      astExpressions.ekBoolean,
      astExpressions.ekChar,
      astExpressions.ekString:
    analyzeLiteral(expr)

  of astExpressions.ekNone:
    failAt(expr.span, "none requires an optional expected type")

  of astExpressions.ekIdentifier:
    if not locals.contains(expr.name) and functions.contains(expr.name):
      functions.referenceFunction(functions.get(expr.name), expr.span)
    else:
      analyzeIdentifier(expr, locals)

  of astExpressions.ekTypeReference:
    failAt(expr.span, "generic type reference must be specialized before semantic analysis")

  of astExpressions.ekCall:
    analyzeValueCall(expr, locals, functions, classes)

  of astExpressions.ekConstruct:
    analyzeConstruction(expr, locals, functions, classes)

  of astExpressions.ekClassRelation:
    failAt(
      expr.span,
      "copy/ref are only valid at persistent class relationship boundaries"
    )

  of astExpressions.ekFieldAccess:
    analyzeFieldAccess(expr, locals, functions, classes)

  of astExpressions.ekMethodCall:
    analyzeValueMethodCall(expr, locals, functions, classes)

  of astExpressions.ekUnary:
    case expr.unaryOp
    of astExpressions.uoNegate:
      analyzeUnaryNegation(expr, locals, functions, classes)
    of astExpressions.uoNot:
      analyzeBooleanNot(expr, locals, functions, classes)

  of astExpressions.ekBinary:
    case expr.op
    of astExpressions.boAnd, astExpressions.boOr:
      analyzeBooleanBinary(expr, locals, functions, classes)
    of astExpressions.boEqual,
        astExpressions.boNotEqual,
        astExpressions.boLess,
        astExpressions.boLessEqual,
        astExpressions.boGreater,
        astExpressions.boGreaterEqual:
      analyzeComparison(expr, locals, functions, classes)
    of astExpressions.boAdd,
        astExpressions.boSubtract,
        astExpressions.boMultiply,
        astExpressions.boDivide:
      analyzeArithmetic(expr, locals, functions, classes)
