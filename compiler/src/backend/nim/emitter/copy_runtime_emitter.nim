## Emits representation-neutral graph-copy memo wrappers backed by hidden Eido runtime code.

import ../../../hir/program as hirProgram
import names
import copy_runtime_bindings

## Renders generated graph-copy memo operations over the hidden Eido CopyRuntime.
proc renderCopyRuntimeSupport*(program: hirProgram.HirProgram): string =
  let bindings = bindCopyRuntime(program)

  result.add "proc " & copyMemoBeginName() & "(): int64 =\n"
  result.add "  " & bindings.beginCopy & "()\n\n"
  result.add "proc " & copyMemoLookupName() & "(memo, source: int64): int64 =\n"
  result.add "  " & bindings.lookup & "(memo, source)\n\n"
  result.add "proc " & copyMemoRememberName() &
    "(memo, source, target: int64) =\n"
  result.add "  " & bindings.remember & "(memo, source, target)\n\n"
  result.add "proc " & copyMemoEndName() & "(memo: int64) =\n"
  result.add "  " & bindings.endCopy & "(memo)\n\n"
