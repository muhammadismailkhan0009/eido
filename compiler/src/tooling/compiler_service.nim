## Exposes protocol-neutral compiler operations for CLI, MCP, LSP, CI, and other tooling adapters.
## Example: adapters can check or compile a multi-source Eido project without parsing human compiler output.

import ../diagnostics/[errors, model]
import ../hir/program as hirProgram
import ../project/model
import ../pipeline/compiler
import ../pipeline/options
import ../pipeline/project_compiler
import ../semantic/effects/behavior_effects
import ../semantic/lifetime/lifetime_analysis
import ../semantic/concurrency/safety_analysis
export behavior_effects, lifetime_analysis, safety_analysis

type
  ProjectCheckResult* = object
    success*: bool
    diagnostics*: seq[CompilerDiagnostic]
    program*: hirProgram.HirProgram

## Checks one Eido project through parsing and semantic analysis without backend emission.
## Example: LSP/MCP callers receive structured diagnostics rather than catching compiler text errors.
proc checkProject*(project: EidoProject, trustedSyntaxModules: seq[string] = @[]): ProjectCheckResult =
  try:
    result.program = analyzeProjectTrusted(project, trustedSyntaxModules)
    result.success = true
  except CompilerError as error:
    result.success = false
    result.diagnostics.add error.diagnostic

## Requires a semantically valid project and returns its analyzed HIR or raises the original structured compiler error.
## Example: compiler-internal tests that need HIR can use this when failure should remain exceptional.
proc requireCheckedProject*(project: EidoProject): hirProgram.HirProgram =
  analyzeProject(project)

## Compiles one Eido project to generated Nim source through the shared project pipeline.
## Example: declarations in main.eido and account.eido are emitted into one backend program.
proc compileProject*(
  project: EidoProject,
  options: CompilationOptions = DefaultCompilationOptions
): string =
  compileProjectToNim(project, options)

## Compiles one complete anonymous Eido source program through the executable pipeline.
## Example: compileSourceToNim("function main() returns Int { return 1; }") returns generated Nim.
proc compileSourceToNim*(
  source: string,
  options: CompilationOptions = DefaultCompilationOptions
): string =
  compileToNim(source, options)

## Compute conservative field/behavior effects on demand for a checked program.
proc analyzeBehaviorEffects*(checked: ProjectCheckResult): BehavioralEffectAnalysis =
  if not checked.success:
    raise newException(ValueError, "behavior effects require a valid checked project")
  inferBehaviorEffects(checked.program)

## Inspect nominal identity escape and binding liveness without changing code generation.
proc analyzeLifetime*(checked: ProjectCheckResult): LifetimeAnalysis =
  if not checked.success:
    raise newException(ValueError, "lifetime analysis requires a valid checked project")
  inferLifetime(checked.program)

## Advisory structured-flow safety inspection; no automatic race-freedom claim.
proc analyzeConcurrencySafety*(checked: ProjectCheckResult): ConcurrencySafetyReport =
  if not checked.success:
    raise newException(ValueError, "concurrency safety requires a valid checked project")
  inspectConcurrency(checked.program)
