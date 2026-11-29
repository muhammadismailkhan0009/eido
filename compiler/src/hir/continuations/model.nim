## Backend-neutral control-flow plan for stackless continuation lowering.
## No scheduler or physical frame allocation is encoded here.
import std/tables
import ../[expressions, statements]
import ../../types/model

type
  ContinuationSlot* = object
    id*: int
    sourceName*: string
    typ*: EidoType
    synthetic*: bool

  ContinuationTermKind* = enum
    ctUnreachable, ctJump, ctBranch, ctPresence, ctReturn,
    ctSuspendCall, ctSuspendMethod

  ContinuationTerm* = object
    kind*: ContinuationTermKind
    target*, alternate*: int
    value*: HirExpr
    call*: HirCall
    methodCall*: HirMethodCall
    # -1 means a void or deliberately discarded call result.
    resultSlot*: int

  ContinuationBlock* = object
    instructions*: seq[HirStmt]
    lexicalExits*: seq[int]
    terminal*: ContinuationTerm

  ContinuationGraph* = object
    entry*: int
    slots*: Table[int, ContinuationSlot]
    blocks*: seq[ContinuationBlock]
    requires*, ensures*: seq[HirExpr]
    ensureResultSlot*: int
    invariantReceiverSlot*: int

## successors participates in model processing.
proc successors*(term: ContinuationTerm): seq[int] =
  case term.kind
  of ctJump, ctSuspendCall, ctSuspendMethod: @[term.target]
  of ctBranch, ctPresence: @[term.target, term.alternate]
  of ctReturn, ctUnreachable: @[]
