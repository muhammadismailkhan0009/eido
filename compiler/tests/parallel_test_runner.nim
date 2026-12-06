## Runs individual compiler and integration tests in isolated processes.
## All selectors share one incrementally built test host; no test result is cached.
import std/[algorithm, hashes, monotimes, os, osproc, sets, strutils, tables, times]

type
  TestSelector = object
    label, suiteName, testName, filter, group: string
  RunningSelector = object
    index: int
    process: Process
    startedAt: MonoTime
    logPath: string

const IntegrationFiles = [
  ("Integration::CLI projects", "cli_project_test.nim"),
  ("Integration::Dependency resolution", "dependency_resolution_package_test.nim"),
  ("Integration::Eido CLI dogfood", "eido_cli_dogfood_test.nim"),
  ("Integration::LSP server", "lsp_server_test.nim"),
  ("Integration::Maps", "maps_test.nim"),
  ("Integration::Value representations", "value_representations_test.nim"),
  ("Integration::Unified I/O", "unified_io_test.nim"),
  ("Integration::TCP networking", "tcp_networking_test.nim"),
  ("Integration::Library-defined syntax", "syntax_extensions_test.nim"),
  ("Integration::Lexical and typed block syntax", "lexical_syntax_test.nim"),
  ("Integration::Embedded syntax providers", "sdk_syntax_test.nim"),
  ("Integration::Definition-site quotation", "quotation_syntax_test.nim"),
  ("Integration::Scoped lambda syntax", "lambda_syntax_test.nim"),
  ("Integration::First-class function references", "function_references_test.nim"),
  ("Integration::Typed private adapters", "private_adapters_test.nim"),
  ("Integration::Typed private helpers", "private_helpers_test.nim"),
  ("Integration::Declaration syntax expansion", "declaration_syntax_test.nim"),
  ("Integration::Typed syntax expansion", "typed_syntax_test.nim"),
  ("Integration::Concurrency atomics", "concurrency_atomics_test.nim"),
  ("Integration::Concurrency workers", "concurrency_workers_test.nim"),
  ("Integration::Concurrency tasks", "concurrency_tasks_test.nim"),
  ("Integration::Concurrency flow", "concurrency_flow_test.nim"),
  ("Integration::Concurrency sync", "concurrency_sync_test.nim"),
  ("Integration::Concurrent memory", "concurrency_memory_test.nim"),
  ("Integration::Concurrency TCP", "concurrency_tcp_test.nim"),
  ("Integration::Native concurrency", "concurrency_atomics/native_test.nim"),
]

## Extracts a static unittest declaration name, preserving exact selector spelling.
proc unittestName(line, prefix: string): string =
  let stripped = line.strip()
  if not stripped.startsWith(prefix & " \"") or not stripped.endsWith("\":"):
    return ""
  stripped[prefix.len + 2 .. ^3]

## Discovers individual tests, including top-level tests outside any suite.
## Ignore embedded Eido source strings; the only conditional test is Linux guard pages.
proc discover(path, group: string): seq[TestSelector] =
  var suiteName = ""
  var inLiteral = false
  var suiteIndent = -1
  for line in readFile(path).splitLines():
    if not inLiteral:
      let indentation = line.len - line.strip(leading = true, trailing = false).len
      let suite = unittestName(line, "suite")
      if suite.len > 0:
        suiteName = suite
        suiteIndent = indentation
      let name = unittestName(line, "test")
      if name.len > 0:
        if indentation <= suiteIndent: suiteName = ""
        when not defined(linux):
          if name == "exact boundary reads and writes never cross inaccessible guard pages":
            continue
        let selector = if suiteName.len == 0: name else: suiteName & "::" & name
        let label = if group.len == 0: selector else: group & "::" & name
        result.add TestSelector(label: label, suiteName: suiteName, testName: name,
          filter: selector, group: if group.len > 0: group else: suiteName & "::")
    if line.count("\"\"\"") mod 2 != 0: inLiteral = not inLiteral

## Formats elapsed wall-clock time for the progress and final timing reports.
proc elapsedLabel(startedAt: MonoTime): string =
  formatFloat((getMonoTime() - startedAt).inMilliseconds.float / 1000.0, ffDecimal, 2) & "s"

## Determines whether the child really ran the requested test, instead of silently passing.
proc reportedStatus(log: string, selector: TestSelector): string =
  var count = 0
  for line in log.splitLines():
    if line.startsWith("EIDO_TEST_RESULT\t"):
      inc count
      let fields = line.split('\t')
      if fields.len != 4 or fields[2] != selector.suiteName or fields[3] != selector.testName:
        return "MISMATCH"
      result = fields[1]
  if count != 1: result = "MISMATCH"

## Builds the test host with checked optimized code and a persistent object cache.
## Concurrent runner invocations fall back to isolated builds rather than race on objects.
proc buildHost(nimCompiler, source, executable, projectRoot, compilerRoot: string,
    jobs: int, withIntegration: bool) =
  let cacheRoot = getCacheDir("eido") / "test-hosts" / $hash(projectRoot)
  createDir(cacheRoot)
  let mode = (if withIntegration: "all" else: "compiler") &
    (if getEnv("EIDO_TEST_DEBUG") == "1": "-debug" else: "-checked")
  let shared = cacheRoot / mode
  createDir(shared)
  let lock = shared / "build-lock"
  let reuse = getEnv("EIDO_TEST_NO_CACHE") != "1" and not existsOrCreateDir(lock)
  let buildDir = if reuse: shared else: executable.parentDir / "build"
  createDir(buildDir)
  defer:
    if reuse: removeDir(lock)
  let output = buildDir / ("test_host" & ExeExt)
  var args = @["c", "--hints:off", "--parallelBuild:" & $jobs,
    "-d:eidoTestReporter", "-d:nimUnittestColor:off",
    "--path:" & compilerRoot / "src", "--path:" & compilerRoot / "tests",
    "--nimcache:" & buildDir / "nimcache", "-o:" & output]
  if getEnv("EIDO_TEST_DEBUG") != "1":
    # Optimize the host, never remove assertions or runtime checks. O1 keeps
    # rebuild latency below a full O3 release build of the large test binary.
    args.add @["-d:release", "--opt:none", "--passC:-O1", "--checks:on",
      "--assertions:on", "--stackTrace:on", "--lineTrace:off"]
  if withIntegration:
    args.add @["--threads:on", "--path:" & projectRoot / "tools/cli/src",
      "--path:" & projectRoot / "tools/lsp/src", "--path:" & projectRoot / "stdlib/native/nim"]
  args.add source
  let buildStarted = getMonoTime()
  let process = startProcess(nimCompiler, args = args, options = {poUsePath, poParentStreams})
  let status = process.waitForExit()
  process.close()
  if status != 0:
    raise newException(OSError, "test host compilation failed (exit " & $status & ")")
  copyFileWithPermissions(output, executable)
  echo "Aggregate compiled in ", buildStarted.elapsedLabel()

## Schedules longest known individual cases first and always reports actual outcomes.
proc runTests() =
  let compilerRoot = currentSourcePath().parentDir.parentDir
  let projectRoot = compilerRoot.parentDir
  let testsRoot = compilerRoot / "tests"
  let integrationRoot = projectRoot / "tests/integration"
  let nimCompiler = getEnv("NIM", "nim")
  let withIntegration = "--with-integration" in commandLineParams()
  let detectedJobs = max(1, countProcessors())
  var jobs = detectedJobs
  let jobsOverride = getEnv("EIDO_TEST_JOBS")
  if jobsOverride.len > 0:
    try:
      let requested = parseInt(jobsOverride)
      if requested <= 0: raise newException(ValueError, "nonpositive")
      jobs = min(requested, detectedJobs)
    except ValueError:
      stderr.writeLine("EIDO_TEST_JOBS must be a positive integer")
      quit(2)
  var selectors: seq[TestSelector]
  for path in walkDirRec(testsRoot):
    if path.endsWith("_test.nim"):
      selectors.add discover(path, "")
  if withIntegration:
    for (group, path) in IntegrationFiles:
      selectors.add discover(integrationRoot / path, group)

  var unique = initHashSet[string]()
  for selector in selectors:
    if selector.filter in unique:
      raise newException(ValueError, "duplicate test selector: " & selector.filter)
    unique.incl selector.filter
  let filter = getEnv("EIDO_TEST_FILTER").toLowerAscii()
  if filter.len > 0:
    var matching: seq[TestSelector]
    for selector in selectors:
      if filter in selector.label.toLowerAscii() or filter in selector.filter.toLowerAscii():
        matching.add selector
    selectors = matching
  if selectors.len == 0:
    stderr.writeLine("No test selectors match EIDO_TEST_FILTER")
    quit(2)

  let timingDir = getCacheDir("eido") / "test-timings"
  createDir(timingDir)
  let timingPath = timingDir / ($hash(testsRoot) & ".tsv")
  var durations = initTable[string, float]()
  if fileExists(timingPath):
    for line in readFile(timingPath).splitLines():
      let fields = line.split('\t')
      if fields.len == 2:
        try: durations[fields[0]] = parseFloat(fields[1])
        except ValueError: discard
  var groupSizes = initCountTable[string]()
  for selector in selectors: groupSizes.inc selector.group
  selectors.sort(proc(a, b: TestSelector): int =
    let estimateA = durations.getOrDefault(a.label,
      durations.getOrDefault(a.group) / max(1, groupSizes[a.group]).float)
    let estimateB = durations.getOrDefault(b.label,
      durations.getOrDefault(b.group) / max(1, groupSizes[b.group]).float)
    let durationOrder = cmp(estimateB, estimateA)
    if durationOrder == 0: cmp(a.label, b.label) else: durationOrder)

  jobs = min(jobs, selectors.len)
  let runDir = getTempDir() / ("eido_test_run_" & $getCurrentProcessId())
  createDir(runDir)
  defer: removeDir(runDir)
  let executable = runDir / ("test_host" & ExeExt)
  # A compiler-only filter need not compile or link the integration harness.
  var needsIntegration = false
  for selector in selectors:
    if selector.group.startsWith("Integration::"): needsIntegration = true
  let source = testsRoot / (if needsIntegration: "all_test_suite.nim" else: "compiler_test_suite.nim")
  echo "Compiling shared test host with ", jobs, " build workers"
  buildHost(nimCompiler, source, executable, projectRoot, compilerRoot, jobs, needsIntegration)
  let started = getMonoTime()
  var lastProgress = started
  var completed, skipped, nextSelector = 0
  var active: seq[RunningSelector]
  var failed: seq[string]
  echo "Running ", selectors.len, " individual tests with ", jobs, " workers"
  while nextSelector < selectors.len or active.len > 0:
    while nextSelector < selectors.len and active.len < jobs:
      let logPath = runDir / ($nextSelector & ".log")
      let command = quoteShell(executable) & " " &
        quoteShell(selectors[nextSelector].filter) & " > " & quoteShell(logPath) & " 2>&1"
      active.add RunningSelector(index: nextSelector,
        process: startProcess(command, workingDir = projectRoot,
          options = {poEvalCommand, poParentStreams}),
        startedAt: getMonoTime(), logPath: logPath)
      inc nextSelector
    var finishedIndex = -1
    while finishedIndex < 0:
      for i, worker in active:
        if not worker.process.running:
          finishedIndex = i
          break
      if finishedIndex < 0:
        if (getMonoTime() - lastProgress).inMilliseconds >= 5000:
          echo "[RUNNING] ", completed, "/", selectors.len, " | active: ", active.len,
            " | failed: ", failed.len, " | elapsed: ", started.elapsedLabel()
          for worker in active:
            echo "  ", selectors[worker.index].label, " (", worker.startedAt.elapsedLabel(), ")"
          flushFile(stdout)
          lastProgress = getMonoTime()
        sleep(5)
    let worker = active[finishedIndex]
    let code = worker.process.waitForExit()
    worker.process.close()
    inc completed
    let selector = selectors[worker.index]
    let log = readFile(worker.logPath)
    let reported = reportedStatus(log, selector)
    let status = if code != 0 or reported notin ["OK", "SKIPPED"]: "FAIL"
      elif reported == "SKIPPED": "SKIP" else: "PASS"
    durations[selector.label] = (getMonoTime() - worker.startedAt).inMilliseconds.float / 1000.0
    echo "[", status, "] ", completed, "/", selectors.len, " ", selector.label,
      " (", worker.startedAt.elapsedLabel(), ")"
    if status == "FAIL":
      failed.add selector.label
      if reported == "MISMATCH":
        stderr.writeLine("Test host did not report exactly the requested test: " & selector.filter)
      stderr.writeLine(log)
    elif status == "SKIP": inc skipped
    flushFile(stdout)
    removeFile(worker.logPath)
    active.delete(finishedIndex)

  var timingText = ""
  for selector, duration in durations:
    timingText.add selector & "\t" & $duration & "\n"
  let temporaryTiming = timingPath & "." & $getCurrentProcessId()
  writeFile(temporaryTiming, timingText)
  moveFile(temporaryTiming, timingPath)
  var slowest = selectors
  slowest.sort(proc(a, b: TestSelector): int = cmp(durations[b.label], durations[a.label]))
  echo "Slowest individual tests:"
  for i in 0 ..< min(15, slowest.len):
    echo "  ", formatFloat(durations[slowest[i].label], ffDecimal, 2), "s  ", slowest[i].label
  echo "Test execution took ", started.elapsedLabel()
  echo "Completed ", selectors.len, " tests: ", selectors.len - failed.len - skipped,
    " passed, ", failed.len, " failed, ", skipped, " skipped"
  if failed.len > 0:
    stderr.writeLine("Failed tests:")
    for selector in failed: stderr.writeLine("  " & selector)
    quit(1)

runTests()
