## Test-only native artifact reuse for runtime-focused integration fixtures.
## CLI/toolchain integration tests deliberately keep the real build commands.
import ../../compiler/src/project/model
import ../../compiler/src/project/modules/loader
import ../../compiler/src/pipeline/options
import ../../compiler/src/tooling/compiler_service
import ../../compiler/tests/support/feature_native_cache
export feature_native_cache.compileFeatureNative

## Loads and compiles the complete project before reusing an identical target binary.
proc buildFixtureModule*(manifestPath, outputPath: string,
    generatedSourcePath: string = "",
    memoryPolicy: MemoryPolicySelection = DefaultMemoryPolicy,
    trustedSyntaxModules: seq[string] = @[]) =
  let project = loadModuleProject(manifestPath, ptExecutable)
  let generated = compileProject(project, CompilationOptions(
    memoryPolicy: memoryPolicy, trustedSyntaxModules: trustedSyntaxModules))
  compileFeatureNative(generated, outputPath, generatedSourcePath)
