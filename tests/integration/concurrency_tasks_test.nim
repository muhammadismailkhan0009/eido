import std/[os, osproc, strutils, unittest]
import cli/build_command
import pipeline/options

suite "Concurrency tasks":
  test "Public compute tasks and structured scope under GC and RC":
    let manifest = "tests/integration/concurrency_tasks/module.yaml"
    for policy in [DefaultMemoryPolicy, selectMemoryPolicy("eido.stdlib.memory.rc")]:
      let outputPath = getTempDir() / ("eido_concurrency_tasks_" & $getCurrentProcessId() & ExeExt)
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
