import std/[os, osproc, strutils, unittest]
import backend/nim/toolchain/compiler as nimCompiler
import project/[model]
import project/modules/loader
import pipeline/options
import tooling/compiler_service

proc heapCountName(generated: string): string =
  for line in generated.splitLines:
    let stripped = line.strip()
    if stripped.startsWith("proc eido_method_") and "_allocationCount(" in stripped:
      return stripped["proc ".len ..< stripped.find('(')]
  raise newException(ValueError, "missing heap count observation")

suite "Concurrent memory":
  test "Parked roots survive allocation churn and collection before shutdown under GC and RC":
    for policy in [DefaultMemoryPolicy, selectMemoryPolicy("eido.stdlib.memory.rc")]:
      let project = loadModuleProject("tests/integration/concurrency_memory/module.yaml", ptExecutable)
      var generated = compileProject(project, CompilationOptions(memoryPolicy: policy))
      let observation = generated.heapCountName()
      let marker = "proc eidoWorld_eido_native_method_NativeScheduler_pause("
      check marker in generated
      generated = generated.replace(marker,
        "proc eido_native_heapCount(): int64 =\n  acquire(eidoPolicyLock)\n  defer: release(eidoPolicyLock)\n  " &
        observation & "()\n\n" & marker)
      let outputPath = getTempDir() / ("eido_concurrent_memory_" & $getCurrentProcessId() & ExeExt)
      let generatedPath = outputPath & "_generated.nim"
      try:
        nimCompiler.compileWithNim(generated, outputPath, generatedPath)
        let execution = execCmdEx(quoteShell(outputPath))
        checkpoint(execution.output)
        check execution.exitCode == 0
        check execution.output.strip() == "0"
      finally:
        for path in [outputPath, generatedPath]:
          if fileExists(path): removeFile(path)
