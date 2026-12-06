import std/[os, osproc, strutils, unittest]
import fixture_native
import pipeline/options

suite "Concurrent TCP":
  test "Single-worker TCP and close races under GC":
    let manifest = "tests/integration/concurrency_tcp/module.yaml"
    let outputPath = getTempDir() / ("eido_concurrency_tcp_" & $getCurrentProcessId() & ExeExt)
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
