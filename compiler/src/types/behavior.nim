## Shared declaration-level behavior metadata, independent of AST and HIR.
## A behavior is a compile-time member compartment, never a runtime object.
import ../source/span

type
  BehaviorDecl* = object
    span*: SourceSpan
    name*: string
    uses*: seq[string]
