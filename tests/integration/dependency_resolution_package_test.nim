import std/[os, osproc, strutils, unittest]
import cli/build_command
import pipeline/options

## Executes the package-owned Eido test binary and returns trimmed output.
proc runPackageTests(executable: string): string =
  execProcess(executable).strip()

suite "Dependency resolution package":
  test "runs under the default tracing GC":
    let manifest = "packages/dependency-resolution/tests/module.yaml"
    let gcOutput = getTempDir() / ("eido_dependency_resolution_gc_" & $getCurrentProcessId())
    let gcGenerated = gcOutput & "_generated.nim"

    defer:
      for path in @[gcOutput, gcGenerated]:
        if fileExists(path):
          removeFile(path)

    buildModuleFile(manifest, gcOutput, gcGenerated, DefaultMemoryPolicy)
    let expected = "dependency-resolution tests passed"
    check runPackageTests(gcOutput) == expected
