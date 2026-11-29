import std/[os, osproc, strutils, unittest]
import cli/build_command
import pipeline/options

suite "Concurrency atomics":
  test "Storage-backed atomic SDK under GC and RC":
    let manifest = "tests/integration/concurrency_atomics/module.yaml"
    for policy in [DefaultMemoryPolicy, selectMemoryPolicy("eido.stdlib.memory.rc")]:
      let outputPath = getTempDir() / ("eido_concurrency_atomics_" & $getCurrentProcessId() & ExeExt)
      let generatedPath = outputPath & "_generated.nim"
      try:
        buildModuleFile(manifest, outputPath, generatedPath, policy)
        let result = execCmdEx(quoteShell(outputPath))
        checkpoint(result.output)
        check result.exitCode == 0
        check result.output.strip() == "0"
      finally:
        for path in [outputPath, generatedPath]:
          if fileExists(path): removeFile(path)

  test "internal task wait handoff rejects duplicate and stale wakes":
    let root = getTempDir() / ("eido_task_transitions_" & $getCurrentProcessId())
    createDir(root)
    defer: removeDir(root)
    writeFile(root / "module.yaml", "module: transitions_test\nsources: [Main.eido, TaskTransitions.eido]\n")
    copyFile("tests/integration/concurrency_atomics/Transitions.eido", root / "Main.eido")
    copyFile("stdlib/concurrency/task/TaskTransitions.eido", root / "TaskTransitions.eido")
    let outputPath = root / ("app" & ExeExt)
    buildModuleFile(root / "module.yaml", outputPath, root / "generated.nim", DefaultMemoryPolicy)
    let result = execCmdEx(quoteShell(outputPath))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "0"
