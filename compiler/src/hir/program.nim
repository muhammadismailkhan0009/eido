## Defines the resolved HIR program root and optional executable entry function.
## Example: executable programs set `hasMain`, while library targets carry declarations without an entry harness.

import ../semantic/symbols/ids
import declarations
import expressions
import ../source/span

type
  ## Source-level provenance for a lowered structured-flow submission.
  ## IDs are lexical within owner, never runtime task identities.
  FlowSubmission* = object
    owner*, adapterName*, targetName*: string
    span*: SourceSpan
    scopeId*, taskId*: int
    dependencies*: seq[int]
    repeated*: bool
    functionCall*: HirCall
    methodCall*: HirMethodCall

  HirProgram* = object
    flowSubmissions*: seq[FlowSubmission]
    interfaces*: seq[HirInterface]
    classes*: seq[HirClass]
    layouts*: seq[HirLayout]
    layoutSelections*: seq[HirLayoutSelection]
    functions*: seq[HirFunction]
    hasMain*: bool
    mainFunctionId*: FunctionId
