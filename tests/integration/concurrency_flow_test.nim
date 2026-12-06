import std/[os, osproc, streams, strutils, unittest]
import fixture_native
import pipeline/options

proc runFlow(fixture: string): tuple[output: string, exitCode: int] =
  let outputPath = getTempDir() / ("eido_flow_" & fixture & "_" & $getCurrentProcessId() & ExeExt)
  let generatedPath = outputPath & "_generated.nim"
  try:
    buildFixtureModule("tests/integration/" & fixture & "/module.yaml", outputPath, generatedPath, DefaultMemoryPolicy)
    let process = startProcess(outputPath, options = {poStdErrToStdOut})
    try:
      result.exitCode = process.waitForExit(30000)
      if result.exitCode == -1:
        process.terminate()
        discard process.waitForExit(5000)
      result.output = process.outputStream.readAll()
    finally: process.close()
  finally:
    for path in [outputPath, generatedPath]:
      if fileExists(path): removeFile(path)

suite "Concurrency flow":
  test "ordinary structured APIs provide equivalent scheduling without syntax extensions":
    let result = runFlow("flow_explicit")
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "0"
  test "nested typed dataflow, heterogeneous dependencies, all policies and failure propagation":
    let result = runFlow("flow")
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "0"
  test "unhandled root flow failure drains scopes and exits nonzero":
    let result = runFlow("flow_failure_root")
    checkpoint(result.output)
    check result.exitCode == 1
    check "flow" in result.output.toLowerAscii
