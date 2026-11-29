## Coordinates Eido expression parsing while semantic expression families live in focused modules.
## Example: `not age < 18 and active` flows through Boolean, comparison, arithmetic, unary, and primary modules.

import std/strutils
import ../../source/span
import ../../diagnostics/errors
import ../lexer/token
import ../ast/expressions
import ../ast/statements
import ../ast/type_references as astTypeRefs
import core
import ../grammar/operators
import type_references as typeRefParser

## Parses a complete currently-supported expression.
## Example: `salary + bonus * 2 >= limit` returns one precedence-aware AST expression.
proc parseExpression*(parser: var Parser): Expr

## Creates a source span covering both sides of a binary expression.
## Example: the span for `a + 5` starts at `a` and ends after `5`.
proc binarySpan(left, right: Expr): SourceSpan =
  coverSpan(left.span, right.span)

include expression/literal_expressions
include expression/call_expressions
include expression/construction_expressions
include expression/grouping_expressions
include expression/field_access_expressions
include expression/primary_expressions
include expression/productions
include expression/precedence

## Parse a complete expression using the registry-aware binding engine.
proc parseExpression*(parser: var Parser): Expr =
  parser.parseBinding("", true)
