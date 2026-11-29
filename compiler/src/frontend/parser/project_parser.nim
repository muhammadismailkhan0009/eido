## Parses every source unit in an Eido project and assembles one declaration universe.
## Example: classes from account.eido and functions from main.eido become one Program before semantic analysis.

import std/tables
import ../../diagnostics/[codes, errors]
import ../../project/model
import ../ast/program
import ../lexer/scanner
import ../grammar/operators
import ../expansion/untyped
import program_parser
import source_structure

## Parses all project sources independently and merges their top-level declarations.
## Example: source-file order does not limit later cross-file name resolution because analysis sees the complete merged Program.
proc parseProject*(project: EidoProject, grammars: Table[string, OperatorRegistry] = default(Table[string, OperatorRegistry])): Program =
  if project.sources.len == 0:
    fail(EmptyProjectDiagnosticCode, "project must contain at least one source unit")

  var parsedSources: seq[Program]
  for sourceUnit in project.sources:
    let grammar = grammars.getOrDefault(sourceUnit.moduleName)
    let parsed = parseProgramSyntax(lexAll(sourceUnit, grammar.extraCharacters()), grammar)
    validateSourceStructure(parsed)
    parsedSources.add parsed

  for index, sourceUnit in project.sources:
    let grammar = grammars.getOrDefault(sourceUnit.moduleName)
    var sourceProgram = parsedSources[index]
    sourceProgram.expandProgram(grammar)
    validateSourceStructure(sourceProgram)
    for item in sourceProgram.imports.mitems:
      if project.modules.len == 0:
        failAt(item.span, "imports require a module project")
      item.moduleName = sourceUnit.moduleName
    result.imports.add sourceProgram.imports

    for index in 0 ..< sourceProgram.interfaces.len:
      sourceProgram.interfaces[index].moduleName = sourceUnit.moduleName
      for methodIndex in 0 ..< sourceProgram.interfaces[index].methods.len:
        sourceProgram.interfaces[index].methods[methodIndex].moduleName =
          sourceUnit.moduleName
    for index in 0 ..< sourceProgram.classes.len:
      sourceProgram.classes[index].moduleName = sourceUnit.moduleName
      for methodIndex in 0 ..< sourceProgram.classes[index].methods.len:
        sourceProgram.classes[index].methods[methodIndex].moduleName =
          sourceUnit.moduleName
    for index in 0 ..< sourceProgram.functions.len:
      sourceProgram.functions[index].moduleName = sourceUnit.moduleName

    result.interfaces.add sourceProgram.interfaces
    for index in 0 ..< sourceProgram.layouts.len:
      sourceProgram.layouts[index].moduleName = sourceUnit.moduleName

    result.classes.add sourceProgram.classes
    result.layouts.add sourceProgram.layouts
    for call in sourceProgram.layoutConfigCalls.mitems:
      call.moduleName = sourceUnit.moduleName
    result.layoutConfigCalls.add sourceProgram.layoutConfigCalls
    result.functions.add sourceProgram.functions
