import std/[os, osproc, strutils, unittest, tempfiles]
import project/model
import project/modules/loader
import pipeline/options
import tooling/compiler_service
import backend/nim/toolchain/compiler as nimCompiler

const
  fixture = "tests/integration/lexical_syntax/module.yaml"
  trust = @["lexical_syntax.provider"]

## Change the consumer source without modifying the on-disk fixture.
proc consumer(source: string): EidoProject =
  result = loadModuleProject(fixture, ptExecutable)
  for unit in result.sources.mitems:
    if unit.path.endsWith("Main.eido") and unit.moduleName == "lexical_syntax":
      unit.text = source

## Substitute an intentionally invalid provider for a negative protocol test.
proc provider(source: string): EidoProject =
  result = loadModuleProject(fixture, ptExecutable)
  for module in result.modules.mitems:
    if module.canonicalName == "lexical_syntax.provider":
      module.syntaxSources[0].text = source

suite "Lexical and typed block syntax":
  test "independent Eido provider sees nested grammar and checked binding identities":
    let project = loadModuleProject(fixture, ptExecutable)
    check not checkProject(project).success
    let generated = compileProject(project, CompilationOptions(
      memoryPolicy: DefaultMemoryPolicy, trustedSyntaxModules: trust))
    let directory = createTempDir("eido-lexical-syntax-", "")
    defer: removeDir(directory)
    let executable = directory / ("fixture" & ExeExt)
    nimCompiler.compileWithNim(generated, executable)
    let result = execCmdEx(quoteShell(executable))
    checkpoint(result.output)
    check result.exitCode == 0
    check result.output.strip() == "49"
  test "local grammar cannot escape its enclosing region":
    for source in [
        "function main() returns Int { return marked [3]; }",
        "function main() returns Int { var total = 0; audit { bump total by 1; } bump total by 2; return total; }",
        "function main() returns Int { return typedMark [3]; }"]:
      let result = checkProject(consumer(source), trust)
      check not result.success
  test "ordinary functions remain callable without lexical forms":
    check checkProject(consumer("function main() returns Int { return marked(3); }"), trust).success
  test "a projected block must type-check before provider inspection":
    let result = checkProject(consumer("function main() returns Int { inspect { var local = missing(); set local = 1; } return 0; }"), trust)
    check not result.success
  test "nested typed block expansion is explicitly rejected in the bounded slice":
    let result = checkProject(consumer("function main() returns Int { inspect { inspect { var local = 8; set local = local + 1; } } return 0; }"), trust)
    check not result.success
    check result.diagnostics.len > 0
    check "nested typed block" in result.diagnostics[0].message
  test "generated statement receives ordinary return-type checking":
    let project = provider("""
function main() {
 while (MacroHost.operations.next()) {
  if (MacroHost.operations.registration()) {
   Grammar.operations.typedBlockProduction("inspect", Grammar.operations.sequence(Grammar.operations.literal("audit"), Grammar.operations.block("body")), "body");
   MacroHost.operations.finishRegistration();
  } else {
   MacroHost.operations.finishStatementExpansion(Syntax.operations.ifElse(Syntax.operations.boolean(true), Syntax.operations.blockOf(Syntax.operations.returnValue(Syntax.operations.stringLiteral("invalid"))), Syntax.operations.emptyBlock()));
  }
 }
}
""")
    var input = project
    for unit in input.sources.mitems:
      if unit.path.endsWith("Main.eido") and unit.moduleName == "lexical_syntax":
        unit.text = "function main() returns Int { audit { var n = 1; } return 0; }"
    let result = checkProject(input, trust)
    check not result.success
  test "a local rule must reference an actual declared region":
    let result = checkProject(provider("""
function main() {
 while (MacroHost.operations.next()) {
  if (MacroHost.operations.registration()) {
   Grammar.operations.regionProduction("Missing", "local", Grammar.operations.sequence(Grammar.operations.literal("tag"), Grammar.operations.expression("value")));
   MacroHost.operations.finishRegistration();
  } else {
   MacroHost.operations.finishExpansion(Syntax.operations.integer(0));
  }
 }
}
"""), trust)
    check not result.success
    check result.diagnostics.len > 0
    check "unknown lexical grammar region" in result.diagnostics[0].message
