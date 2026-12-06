import std/[os, osproc, strutils, unittest]
import fixture_native
import pipeline/options

suite "Concurrency synchronization":
  test "Public synchronization under GC":
    let manifest = "tests/integration/concurrency_sync/module.yaml"
    let outputPath = getTempDir() / ("eido_concurrency_sync_" & $getCurrentProcessId() & ExeExt)
    let generatedPath = outputPath & "_generated.nim"
    try:
      buildFixtureModule(manifest, outputPath, generatedPath, DefaultMemoryPolicy)
      let result = execCmdEx(quoteShell(outputPath))
      checkpoint(result.output)
      check result.exitCode == 0
      check result.output.strip() == "0"
    finally:
      for path in [outputPath, generatedPath]:
        if fileExists(path): removeFile(path)
