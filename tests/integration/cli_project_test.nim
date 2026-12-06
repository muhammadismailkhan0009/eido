import std/[os, osproc, strutils, unittest]
import cli/[arguments, build_command, check_command, doc_command, project_layout, run_command, test_command]

proc freshProject(name: string): string =
  result = getTempDir() / ("eido_cli_" & name & "_" & $getCurrentProcessId())
  if dirExists(result):
    removeDir(result)
  createDir(result)

suite "CLI project integration":

  test "parses help and version commands":
    check parseArgs(@[]).command == ccHelp
    check parseArgs(@["--help"]).command == ccHelp
    check parseArgs(@["help"]).command == ccHelp
    check parseArgs(@["--version"]).command == ccVersion
    check parseArgs(@["version"]).command == ccVersion

  test "parses project commands without an explicit manifest":
    check parseArgs(@["build"]).command == ccBuild
    check parseArgs(@["check"]).command == ccCheck
    check parseArgs(@["doc"]).command == ccDoc
    check parseArgs(@["run", "--", "approve", "Acme"]).command == ccRun
    check parseArgs(@["test"]).command == ccTest
    check parseArgs(@["clean"]).command == ccClean

  test "parses standalone compilation independently of module projects":
    let options = parseArgs(@["compile", "Main.eido", "Helper.eido", "-o", "app"])
    check options.command == ccCompile
    check options.sourcePaths == @["Main.eido", "Helper.eido"]
    check options.outputPath == "app"

  test "parses test targets and memory policy selection":
    let directoryTarget = parseArgs(@[
      "test", "packages/dependency-resolution", "--memory=shop.memory.experimental"
    ])
    check directoryTarget.command == ccTest
    check directoryTarget.testTarget == "packages/dependency-resolution"
    check directoryTarget.memoryPolicy.moduleName == "shop.memory.experimental"

    let manifestTarget = parseArgs(@[
      "test", "packages/dependency-resolution/module.yaml"
    ])
    check manifestTarget.testTarget == "packages/dependency-resolution/module.yaml"

  test "parses memory policy selection for build run and compile":
    let buildOptions = parseArgs(@["build", "--memory=manual"])
    check buildOptions.memoryPolicy == NoMemoryPolicy

    let runOptions = parseArgs(@[
      "run", "shop/module.yaml", "--memory=manual", "--", "arg"
    ])
    check runOptions.memoryPolicy == NoMemoryPolicy
    check runOptions.applicationArgs == @["arg"]

    let compileOptions = parseArgs(@[
      "compile", "Main.eido", "--memory=manual", "-o", "app"
    ])
    check compileOptions.memoryPolicy == NoMemoryPolicy

    check parseArgs(@["build"]).memoryPolicy == DefaultMemoryPolicy

    let customPolicy = parseArgs(@[
      "build", "--memory=shop.memory.experimental"
    ])
    check customPolicy.memoryPolicy.moduleName == "shop.memory.experimental"

  test "uses a conventional project build layout":
    let root = freshProject("layout")
    defer:
      if dirExists(root):
        removeDir(root)

    writeFile(root / "module.yaml", "module: shop\nsources: []\nchildren: []\ndependencies: []\nexports: []\nprovides: {}\nadopts: []\n")
    let layout = projectLayout(root / "module.yaml")

    check layout.buildDirectory == root / "build"
    check layout.executablePath == root / "build" / "bin" / "shop"
    check layout.generatedSourcePath == root / "build" / "generated" / "nim" / "shop_generated.nim"
    check layout.documentationDirectory == root / "build" / "docs"

  test "preserves executable project names while sanitizing backend artifacts":
    let root = freshProject("hyphen_layout")
    defer:
      if dirExists(root):
        removeDir(root)

    writeFile(root / "module.yaml", "module: customer-orders\nsources: []\nchildren: []\ndependencies: []\nexports: []\nprovides: {}\nadopts: []\n")
    let layout = projectLayout(root / "module.yaml")

    check layout.executablePath == root / "build" / "bin" / "customer-orders"
    check layout.generatedSourcePath ==
      root / "build" / "generated" / "nim" / "customer_orders_generated.nim"

  test "clean removes only the default project build tree":
    let root = freshProject("clean")
    defer:
      if dirExists(root):
        removeDir(root)

    writeFile(root / "module.yaml", "module: shop\nsources: []\nchildren: []\ndependencies: []\nexports: []\nprovides: {}\nadopts: []\n")
    let layout = projectLayout(root / "module.yaml")
    layout.prepareProjectLayout()
    writeFile(layout.executablePath, "artifact")
    writeFile(root / "keep.txt", "source-owned")

    layout.cleanProjectLayout()

    check not dirExists(layout.buildDirectory)
    check fileExists(root / "keep.txt")

  test "run builds and forwards application arguments":
    let root = freshProject("run")
    defer:
      if dirExists(root):
        removeDir(root)

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", """
      function main() returns String { return Process.operations.argument(0); }
    """)

    let layout = projectLayout(root / "module.yaml")
    let exitCode = runModuleProject(
      root / "module.yaml",
      @["forwarded"],
      layout
    )

    check exitCode == 0
    check fileExists(layout.executablePath)
  test "test command discovers and runs project-owned tests":
    let root = freshProject("test_command")
    defer:
      if dirExists(root):
        removeDir(root)

    createDir(root / "tests")
    writeFile(root / "module.yaml", """
      module: sample
      sources: []
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "tests" / "module.yaml", """
      module: sample_tests
      sources:
        - Main.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "tests" / "Main.eido", "function main() {}")

    check resolveTestManifest(root) == root / "tests" / "module.yaml"
    check resolveTestManifest(root / "module.yaml") == root / "tests" / "module.yaml"
    check runProjectTests(root) == 0

  test "no automatic policy builds a primitive module with implicit stdlib":
    let root = freshProject("manual_strategy")
    defer:
      if dirExists(root):
        removeDir(root)

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(
      root / "Main.eido",
      "function main() returns Int { return 7; }"
    )

    let outputPath = root / "app"
    buildModuleFile(
      root / "module.yaml",
      outputPath,
      memoryPolicy = NoMemoryPolicy
    )

    check execProcess(outputPath).strip() == "7"

  test "parses manifest-driven build with output option":
    let options = parseArgs(@[
      "build", "shop/module.yaml", "-o", "bin/app"
    ])

    check options.command == ccBuild
    check options.modulePath == "shop/module.yaml"
    check options.outputPath == "bin/app"

  test "parses manifest-driven check":
    let options = parseArgs(@["check", "shop/module.yaml"])

    check options.command == ccCheck
    check options.modulePath == "shop/module.yaml"

  test "parses documentation output directory":
    let options = parseArgs(@[
      "doc", "shop/module.yaml", "-o", "site/api"
    ])

    check options.command == ccDoc
    check options.modulePath == "shop/module.yaml"
    check options.outputPath == "site/api"

    let stdlibOptions = parseArgs(@[
      "doc", "--stdlib", "-o", "site/stdlib"
    ])
    check stdlibOptions.command == ccDoc
    check stdlibOptions.documentStdlib
    check stdlibOptions.outputPath == "site/stdlib"

    expect ValueError:
      discard parseArgs(@[
        "doc", "shop/module.yaml", "--stdlib"
      ])

  test "generates browsable HTML and JSON API documentation":
    let root = freshProject("docs")
    let outputDirectory = root / "site"
    defer:
      if dirExists(root):
        removeDir(root)

    writeFile(root / "module.yaml", """
      module: shop
      sources:
        - Factory.eido
        - Order.eido
      children: []
      dependencies: []
      exports:
        - Factory
      provides: {}
      adopts: []
    """)
    writeFile(root / "Factory.eido", """
      /// Public construction surface.
      class Factory {
          behavior operations {
              /// Creates an order.
              function create(Int id) returns Order {
                  return Order { operations.id = id; };
              }
          }
      }
    """)
    writeFile(root / "Order.eido", """
      /// Public order data.
      class Order {
          behavior operations {
              /// Order identifier.
              Int id;
          }
      }
    """)

    generateModuleDocumentation(root / "module.yaml", outputDirectory)

    check fileExists(outputDirectory / "index.html")
    check fileExists(outputDirectory / "api.json")
    let html = readFile(outputDirectory / "index.html")
    let json = readFile(outputDirectory / "api.json")
    check "Public API" in html
    check "Public construction surface." in html
    check "Storage&lt;T&gt;" in html
    check "\"canonicalName\": \"shop.Order\"" in json

  test "generates standard library documentation from embedded SDK sources":
    let root = freshProject("stdlib_docs")
    let outputDirectory = root / "stdlib"
    defer:
      if dirExists(root):
        removeDir(root)

    generateStdlibDocumentation(outputDirectory)

    let html = readFile(outputDirectory / "index.html")
    let json = readFile(outputDirectory / "api.json")
    check "eido.stdlib.process" in html
    check "Process-wide operations supplied by the active Eido backend/runtime." in html
    check "ManagedGcRuntime" in html
    check "Module-internal" in html
    check "\"project\": \"eido.stdlib\"" in json

  test "rejects source-file project entrypoints":
    expect ValueError:
      discard parseArgs(@["check", "src/main.eido"])

  test "checks a module project without invoking backend compilation":
    let root = freshProject("check")
    let generatedPath = root / "generated.nim"
    defer:
      if dirExists(root):
        removeDir(root)

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Main.eido
        - Account.eido
        - Functions.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", """
      function main() {
        var account = Account { operations.balance = 42; };
        read(account);
      }
    """)
    writeFile(root / "Account.eido", """
      class Account { behavior operations { Int balance; } }
    """)
    writeFile(root / "Functions.eido", """
      function read(Account account) returns Int { return account.operations.balance; }
    """)

    let result = checkModuleFile(root / "module.yaml")

    check result.success
    check result.diagnostics.len == 0
    check not fileExists(generatedPath)

  test "returns structured diagnostics from module check":
    let root = freshProject("check_error")
    defer:
      if dirExists(root):
        removeDir(root)

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", "function main() { broken(); }")

    let result = checkModuleFile(root / "module.yaml")

    check not result.success
    check result.diagnostics.len == 1
    check result.diagnostics[0].code == "EIDO1000"
    check result.diagnostics[0].span.sourcePath == root / "Main.eido"

  test "builds a multi-source module project into one native executable":
    let root = freshProject("build")
    let outputPath = root / "app"
    defer:
      if dirExists(root):
        removeDir(root)

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Main.eido
        - Account.eido
        - Functions.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", """
      function main() returns Int {
        var account = Account { operations.balance = 42; };
        return read(account);
      }
    """)
    writeFile(root / "Account.eido", """
      class Account { behavior operations { Int balance; } }
    """)
    writeFile(root / "Functions.eido", """
      function read(Account account) returns Int { return account.operations.balance; }
    """)

    buildModuleFile(root / "module.yaml", outputPath)
    let output = execProcess(outputPath).strip()

    check output == "42"


  test "builds module interface provider and dispatches through public contract":
    let root = freshProject("interface_modules")
    let outputPath = root / "interface_app"
    defer:
      if dirExists(root):
        removeDir(root)

    createDir(root / "payments")
    createDir(root / "payments" / "processor")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        payments: { path: payments }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)

    writeFile(root / "payments" / "module.yaml", """
      module: payments
      sources:
        - PaymentService.eido
        - Payments.eido
      children:
        processor: { path: processor }
      dependencies: []
      exports:
        - PaymentService
        - Payments
      provides:
        PaymentService:
          by: processor
      adopts:
        - processor.ProcessorFactory
    """)
    writeFile(root / "payments" / "PaymentService.eido", """
      interface PaymentService {
        function value() returns Int;
      }
    """)
    writeFile(root / "payments" / "Payments.eido", """
      class Payments {
        behavior operations {
          function service() returns PaymentService {
            return ProcessorFactory.operations.create();
          }
        }
      }
    """)

    writeFile(root / "payments" / "processor" / "module.yaml", """
      module: processor
      sources:
        - HiddenService.eido
        - ProcessorFactory.eido
      children: []
      dependencies: []
      exports:
        - ProcessorFactory
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "processor" / "HiddenService.eido", """
      class HiddenService implements PaymentService {
        behavior operations {
          Int stored;

          function value() returns Int {
            return self.operations.stored;
          }
        }
      }
    """)
    writeFile(root / "payments" / "processor" / "ProcessorFactory.eido", """
      class ProcessorFactory {
        behavior operations {
          function create() returns PaymentService {
            return HiddenService { operations.stored = 42; };
          }
        }
      }
    """)

    writeFile(root / "app" / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children: []
      dependencies:
        - payments
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        var service = Payments.operations.service();
        return service.value();
      }
    """)

    buildModuleFile(root / "module.yaml", outputPath)
    check execProcess(outputPath).strip() == "42"


  test "builds exported interface with transitive ordinary class API":
    let root = freshProject("class_api_closure")
    let outputPath = root / "class_api_app"
    defer:
      if dirExists(root):
        removeDir(root)

    createDir(root / "payments")
    createDir(root / "payments" / "processor")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        payments: { path: payments }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)

    writeFile(root / "payments" / "module.yaml", """
      module: payments
      sources:
        - PaymentRequest.eido
        - PaymentResult.eido
        - PaymentService.eido
        - Payments.eido
      children:
        processor: { path: processor }
      dependencies: []
      exports:
        - PaymentService
        - Payments
      provides:
        PaymentService:
          by: processor
      adopts:
        - processor.ProcessorFactory
    """)
    writeFile(root / "payments" / "PaymentRequest.eido", """
      class PaymentRequest {
        behavior operations {
          Int amount;

          function doubled() returns Int {
            return self.operations.amount * 2;
          }
        }
      }
    """)
    writeFile(root / "payments" / "PaymentResult.eido", "class PaymentResult { behavior operations { Int code; } }")
    writeFile(root / "payments" / "PaymentService.eido", """
      interface PaymentService {
        function pay(PaymentRequest request) returns PaymentResult;
      }
    """)
    writeFile(root / "payments" / "Payments.eido", """
      class Payments {
        behavior operations {
          function service() returns PaymentService {
            return ProcessorFactory.operations.create();
          }
        }
      }
    """)

    writeFile(root / "payments" / "processor" / "module.yaml", """
      module: processor
      sources:
        - HiddenService.eido
        - ProcessorFactory.eido
      children: []
      dependencies: []
      exports:
        - ProcessorFactory
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "processor" / "HiddenService.eido", """
      class HiddenService implements PaymentService {
        behavior operations {
          Int offset;

          function pay(PaymentRequest request) returns PaymentResult {
            return PaymentResult {
              operations.code = request.operations.doubled() + self.operations.offset;
            };
          }
        }
      }
    """)
    writeFile(root / "payments" / "processor" / "ProcessorFactory.eido", """
      class ProcessorFactory {
        behavior operations {
          function create() returns PaymentService {
            return HiddenService { operations.offset = 0; };
          }
        }
      }
    """)

    writeFile(root / "app" / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children: []
      dependencies:
        - payments
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        var request = PaymentRequest { operations.amount = 21; };
        var service = Payments.operations.service();
        var outcome = service.pay(request);
        return outcome.operations.code;
      }
    """)

    buildModuleFile(root / "module.yaml", outputPath)
    check execProcess(outputPath).strip() == "42"

  test "builds duplicate module-local class names with explicit qualification":
    let root = freshProject("qualified_nominals")
    let outputPath = root / "qualified_app"
    defer:
      if dirExists(root):
        removeDir(root)

    createDir(root / "payments")
    createDir(root / "users")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        payments: { path: payments }
        users: { path: users }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)

    writeFile(root / "payments" / "module.yaml", """
      module: payments
      sources:
        - Result.eido
        - Factory.eido
      children: []
      dependencies: []
      exports:
        - Factory
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "Result.eido", "class Result { behavior operations { Int code; } }")
    writeFile(root / "payments" / "Factory.eido", """
      class Factory {
        behavior operations {
          function create() returns Result {
            return Result { operations.code = 20; };
          }
        }
      }
    """)

    writeFile(root / "users" / "module.yaml", """
      module: users
      sources:
        - Result.eido
        - Factory.eido
      children: []
      dependencies: []
      exports:
        - Factory
      provides: {}
      adopts: []
    """)
    writeFile(root / "users" / "Result.eido", "class Result { behavior operations { Int score; } }")
    writeFile(root / "users" / "Factory.eido", """
      class Factory {
        behavior operations {
          function create() returns Result {
            return Result { operations.score = 22; };
          }
        }
      }
    """)

    writeFile(root / "app" / "module.yaml", """
      module: app
      sources:
        - Main.eido
        - Functions.eido
      children: []
      dependencies:
        - payments
        - users
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        var payment = payments.Factory.operations.create();
        var user = users.Factory.operations.create();
        return readPayment(payment) + readUser(user);
      }
    """)
    writeFile(root / "app" / "Functions.eido", """
      function readPayment(payments.Result value) returns Int {
        return value.operations.code;
      }

      function readUser(users.Result value) returns Int {
        return value.operations.score;
      }
    """)

    buildModuleFile(root / "module.yaml", outputPath)
    check execProcess(outputPath).strip() == "42"

  test "builds module project with class-owned native method":
    let root = freshProject("module_native_method")
    let outputPath = root / "native_app"
    defer:
      if dirExists(root):
        removeDir(root)

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Main.eido
        - Console.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", """
      function main() {
        Console.operations.writeLine("hello");
      }
    """)
    writeFile(root / "Console.eido", """
      class Console {
        behavior operations {
          native function writeLine(String value);
        }
      }
    """)

    buildModuleFile(root / "module.yaml", outputPath)
    check execProcess(outputPath).strip() == "hello"
