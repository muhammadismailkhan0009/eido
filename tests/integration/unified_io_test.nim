import std/[os, osproc, streams, strutils, unittest]
import cli/build_command
import pipeline/options

## Build and run native fixtures in an isolated temporary directory.
proc runFixture(fixture: string, fileArguments: bool): tuple[output: string, exitCode: int] =
  let root = getTempDir() / ("eido_unified_io_" & fixture & "_" & $getCurrentProcessId())
  createDir(root)
  defer: removeDir(root)
  let executable = root / ("fixture" & ExeExt)
  buildModuleFile("tests/integration/" & fixture & "/module.yaml", executable,
    root / "generated.nim", DefaultMemoryPolicy)
  let args = if fileArguments:
      @[root / "sequential-ü.bin", root / "first.bin", root / "second.bin",
        (when defined(windows): "windows" else: "posix")]
    else: @[]
  let process = startProcess(executable, args = args, options = {poStdErrToStdOut})
  try:
    result.exitCode = process.waitForExit(60000)
    if result.exitCode == -1:
      process.terminate()
      discard process.waitForExit(5000)
    result.output = process.outputStream.readAll()
  finally: process.close()

suite "Unified I/O":
  test "stream contracts, partial transfers, buffers, resource ownership and fault cleanup":
    let result = runFixture("unified_io", false)
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "0"
  test "files, paths, directories, text, positional transfers and concurrent completion":
    let result = runFixture("unified_files", true)
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "0"
