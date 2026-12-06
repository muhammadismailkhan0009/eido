## Executable entrypoint connecting the default Eido project tool to reusable compiler APIs.

import std/os
import ../../../compiler/src/diagnostics/[errors, formatting]
import ../../../compiler/src/project/discovery
import ../../../compiler/src/tooling/compiler_service
import cli/[
  arguments, build_command, check_command, clean_command, doc_command,
  project_layout, run_command, test_command, version
]

## Resolves the explicit or discovered project manifest for project-oriented commands.
proc resolvedManifest(options: CliOptions): string =
  resolveProjectManifest(options.modulePath)

when isMainModule:
  try:
    let options = parseArgs(commandLineParams())

    case options.command
    of ccHelp:
      echo usage()

    of ccVersion:
      echo "Eido " & EidoVersion

    of ccBuild:
      let manifestPath = resolvedManifest(options)
      let layout = projectLayout(manifestPath)
      if options.outputPath.len > 0:
        buildModuleFile(
          manifestPath,
          options.outputPath,
          memoryPolicy = options.memoryPolicy,
          trustedSyntaxModules = options.trustedSyntaxModules
        )
        echo "Built " & options.outputPath
      else:
        layout.prepareProjectLayout()
        buildModuleFile(
          manifestPath,
          layout.executablePath,
          layout.generatedSourcePath,
          options.memoryPolicy,
          options.trustedSyntaxModules
        )
        echo "Built " & layout.executablePath

    of ccCheck:
      let manifestPath = resolvedManifest(options)
      let checkResult = checkModuleFile(manifestPath, options.trustedSyntaxModules)
      for diagnostic in checkResult.diagnostics:
        stderr.writeLine(formatDiagnostic(diagnostic))

      if not checkResult.success:
        quit(1)

      if options.concurrencySafety:
        let safety = analyzeConcurrencySafety(checkResult)
        for diagnostic in safety.diagnostics:
          stderr.writeLine(formatDiagnostic(diagnostic))
        echo "Flow safety inspection: ", safety.tasks.len, " task sites, ",
          safety.conflicts.len, " potential field conflicts, ",
          safety.orderedPairs, " ordered pairs; not a race-freedom proof"
      echo "Check passed"

    of ccDoc:
      if options.documentStdlib:
        let outputDirectory =
          if options.outputPath.len > 0:
            options.outputPath
          else:
            getCurrentDir() / "build" / "docs" / "stdlib"
        generateStdlibDocumentation(outputDirectory)
        echo "Documented " & outputDirectory
      else:
        let manifestPath = resolvedManifest(options)
        let outputDirectory =
          if options.outputPath.len > 0:
            options.outputPath
          else:
            projectLayout(manifestPath).documentationDirectory
        generateModuleDocumentation(manifestPath, outputDirectory)
        echo "Documented " & outputDirectory

    of ccRun:
      let manifestPath = resolvedManifest(options)
      let layout = projectLayout(manifestPath)
      let exitCode = runModuleProject(
        manifestPath,
        options.applicationArgs,
        layout,
        options.memoryPolicy,
        options.trustedSyntaxModules
      )
      if exitCode != 0:
        quit(exitCode)

    of ccTest:
      let exitCode = runProjectTests(options.testTarget, options.memoryPolicy)
      if exitCode != 0:
        quit(exitCode)

    of ccClean:
      let manifestPath = resolvedManifest(options)
      cleanModuleProject(manifestPath)
      echo "Cleaned " & projectLayout(manifestPath).buildDirectory

    of ccCompile:
      buildFiles(
        options.sourcePaths,
        options.outputPath,
        options.memoryPolicy
      )
      echo "Built " & options.outputPath

  except CompilerError as error:
    stderr.writeLine(formatDiagnostic(error.diagnostic))
    quit(1)
  except CatchableError as error:
    stderr.writeLine("error: " & error.msg)
    quit(1)
