## Defines syntax-tree nodes for Eido statements. Example: `notify(10);` becomes an `skCall` statement and `return;` is a return with no value.

import ../../source/span
import expressions

type
  StmtKind* = enum
    skVar,
    skAssign,
    skCall,
    skReturn,
    skIf,
    skExists,
    skWhile,
    skFor,
    skBreak,
    skContinue,
    skExtension

  GrammarCapture* = object
    name*: string
    isType*: bool
    capturedType*: TypeRef
    case isBlock*: bool
    of true:
      body*: seq[Stmt]
    of false:
      value*: Expr

  ## Immutable facts for a checked lexical region. The worker receives only
  ## request-local indices and ordinary type/call names, never compiler objects.
  TypedRegionFact* = object
    kind*, role*, typeName*, callableName*: string
    binding*: int
    children*: seq[int]

  TypedRegionExpansion* = proc(body: seq[Stmt], facts: seq[TypedRegionFact],
    span: SourceSpan): Stmt {.closure.}

  Stmt* = ref object
    span*: SourceSpan
    typedRegionExpansion*: TypedRegionExpansion
    # Contextual flow annotations are retained through ordinary source checking.
    flowRegion*: bool
    flowPolicy*: int # zero = ordinary statement; 1..4 = execution policy + 1
    case kind*: StmtKind
    of skVar:
      name*: string
      initializer*: Expr
    of skAssign:
      target*: Expr
      assignedValue*: Expr
    of skCall:
      call*: Expr
    of skReturn:
      value*: Expr
    of skIf:
      condition*: Expr
      thenBranch*: seq[Stmt]
      elseBranch*: seq[Stmt]
    of skExists:
      existsTarget*: Expr
      existsBody*: seq[Stmt]
    of skWhile:
      whileCondition*: Expr
      body*: seq[Stmt]
    of skFor:
      forInitializer*: Stmt
      forCondition*: Expr
      forUpdate*: Stmt
      forBody*: seq[Stmt]
    of skBreak, skContinue:
      discard
    of skExtension:
      extensionIdentity*: string
      extensionCaptures*: seq[GrammarCapture]
