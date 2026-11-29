## Exercise private worker ABI through test-only module surfaces. Production SDK
## does not export raw worker records or the entry interface.
import std/[os, osproc, strutils, unittest]
import project/[model]
import project/modules/loader
import tooling/compiler_service
import pipeline/options
import backend/nim/toolchain/compiler

suite "Concurrent Eido workers":
  test "typed fork, join, park and publication under GC and RC":
    for policy in [DefaultMemoryPolicy, selectMemoryPolicy("eido.stdlib.memory.rc")]:
      var project = loadModuleProject("tests/integration/concurrency_workers/module.yaml", ptExecutable)
      for module in project.modules.mitems:
        if module.canonicalName == project.rootModule:
          module.dependencies.add "eido.stdlib.concurrency"
        if module.canonicalName == "eido.stdlib.concurrency":
          module.exports.add "NativeWorkers"
          module.exports.add "WorkerEntry"
          module.allowsExternalImplementation.add "WorkerEntry"
      let source = compileProject(project, CompilationOptions(memoryPolicy: policy))
      let root = getTempDir() / ("eido_workers_" & $getCurrentProcessId())
      createDir(root)
      defer: removeDir(root)
      let output = root / ("app" & ExeExt)
      compileWithNim(source, output, root / "generated.nim")
      let run = execCmdEx(quoteShell(output))
      checkpoint run.output
      check run.exitCode == 0
      check run.output.strip() == "0"
