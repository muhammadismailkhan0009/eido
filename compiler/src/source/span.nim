## Defines source locations shared by every compiler phase.
## Example: a span can identify `src/account.eido:3:9` and the exact source offsets for `salary`.

import source_unit

type
  SourceSpan* = object
    sourceId*: SourceId
    sourcePath*: string
    sourceOrigin*: SourceOrigin
    embeddedSdk*: bool
    startOffset*: int
    endOffset*: int
    line*: int
    column*: int
    expansionOrigin*: string

## Creates a span from explicit source identity and coordinates.
## Example: a token at line 3, column 9 in account.eido retains that file identity through later compiler phases.
proc initSourceSpan*(
  sourceId: SourceId,
  sourcePath: string,
  startOffset, endOffset, line, column: int,
  sourceOrigin: SourceOrigin = soOrdinary,
  embeddedSdk: bool = false
): SourceSpan =
  SourceSpan(
    sourceId: sourceId,
    sourcePath: sourcePath,
    sourceOrigin: sourceOrigin,
    embeddedSdk: embeddedSdk,
    startOffset: startOffset,
    endOffset: endOffset,
    line: line,
    column: column
  )

## Identifies generated nodes without altering the coordinates or the spans of spliced syntax.
## The provider identity is compiler-owned, not supplied by the recipe.
proc withExpansionOrigin*(span: SourceSpan, identity: string): SourceSpan =
  result = span
  if identity.len == 0: return
  if result.expansionOrigin.len == 0:
    result.expansionOrigin = identity
  elif result.expansionOrigin != identity and result.expansionOrigin.len < 2048:
    result.expansionOrigin.add(" -> " & identity)

## Reports whether this source span belongs to any compiler-injected hidden runtime code.
proc isHiddenRuntime*(span: SourceSpan): bool =
  span.sourceOrigin in {soLanguageRuntime, soMemoryPolicyRuntime}

## Reports whether this source span belongs to the selected memory-policy runtime.
proc isMemoryPolicyRuntime*(span: SourceSpan): bool =
  span.sourceOrigin == soMemoryPolicyRuntime

## Reports whether this source span belongs to the built-in language runtime.
proc isLanguageRuntime*(span: SourceSpan): bool =
  span.sourceOrigin == soLanguageRuntime

## Covers two spans that originate from the same source unit.
## Example: combining the spans of `a` and `5` produces the span for `a + 5`.
proc coverSpan*(first, last: SourceSpan): SourceSpan =
  result = initSourceSpan(
    first.sourceId,
    first.sourcePath,
    first.startOffset,
    last.endOffset,
    first.line,
    first.column,
    first.sourceOrigin,
    first.embeddedSdk
  )
  result.expansionOrigin = first.expansionOrigin
