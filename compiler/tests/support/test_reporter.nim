## Machine-readable results let the runner reject selectors that execute no test.
import std/unittest

type
  SelectorReporter = ref object of OutputFormatter

## Retains the standard failure information without printing every unselected suite.
method failureOccurred(formatter: SelectorReporter, checkpoints: seq[string],
    stackTrace: string) =
  if stackTrace.len > 0: echo stackTrace
  for checkpoint in checkpoints: echo "    ", checkpoint

## Reports actual execution, including explicit platform-dependent skips.
method testEnded(formatter: SelectorReporter, result: TestResult) =
  echo "EIDO_TEST_RESULT\t", result.status, "\t", result.suiteName, "\t", result.testName

addOutputFormatter(SelectorReporter())
