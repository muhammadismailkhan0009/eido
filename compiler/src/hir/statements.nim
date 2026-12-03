## Defines typed, resolved HIR statements. Example: `notify(10);` stores a resolved `HirCall`, while `return;` stores no value.

import ../source/span
import ../types/model
import ../semantic/symbols/ids
import expressions

type
  HirStmtKind* = enum
    hskVar,
    hskAssign,
    hskFieldSet,
    hskClassFieldSet,
    hskCall,
    hskMethodCall,
    hskReturn,
    hskIf,
    hskExists,
    hskWhile,
    hskFor,
    hskBreak,
    hskContinue,
    hskTrap

  HirStmt* = ref object
    span*: SourceSpan
    flowRegion*: bool
    flowPolicy*: int
    case kind*: HirStmtKind
    of hskVar:
      localId*: LocalId
      sourceName*: string
      typ*: EidoType
      initializer*: HirExpr
    of hskAssign:
      targetId*: LocalId
      targetName*: string
      assignedValue*: HirExpr
    of hskFieldSet:
      receiverId*: LocalId
      fieldName*: string
      fieldValue*: HirExpr
    of hskClassFieldSet:
      classFieldOwner*: EidoType
      classFieldName*: string
      classFieldValue*: HirExpr
    of hskCall:
      call*: HirCall
    of hskMethodCall:
      methodCall*: HirMethodCall
    of hskReturn:
      value*: HirExpr
    of hskIf:
      condition*: HirExpr
      thenBranch*: seq[HirStmt]
      elseBranch*: seq[HirStmt]
    of hskExists:
      existsValue*: HirExpr
      existsBody*: seq[HirStmt]
    of hskWhile:
      whileCondition*: HirExpr
      body*: seq[HirStmt]
    of hskFor:
      forInitializer*: HirStmt
      forCondition*: HirExpr
      forUpdate*: HirStmt
      forBody*: seq[HirStmt]
    of hskBreak, hskContinue, hskTrap:
      discard
