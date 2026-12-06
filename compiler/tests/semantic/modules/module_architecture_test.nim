import std/[os, strutils, unittest]
import project/model
import project/modules/loader
import tooling/compiler_service

## Documents the freshModuleDir module helper behavior.
proc freshModuleDir(name: string): string =
  result = getTempDir() / ("eido_arch_" & name & "_" & $getCurrentProcessId())
  if dirExists(result):
    removeDir(result)
  createDir(result)

## Documents the checkModule module helper behavior.
proc checkModule(root: string): ProjectCheckResult =
  checkProject(loadModuleProject(root / "module.yaml", ptExecutable))

suite "Module architecture":
  test "direct dependency may call an exported static class":
    let root = freshModuleDir("public_static")
    defer: removeDir(root)
    createDir(root / "logging")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources:
        - Main.eido
      children:
        logging: { path: logging }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", "function main() {}")

    writeFile(root / "logging" / "module.yaml", """
      module: logging
      sources:
        - Logging.eido
      children: []
      dependencies: []
      exports:
        - Logging
      provides: {}
      adopts: []
    """)
    writeFile(root / "logging" / "Logging.eido", """
      class Logging {
        behavior operations {
          function write(String value) {}
        }
      }
    """)

    writeFile(root / "app" / "module.yaml", """
      module: app
      sources:
        - App.eido
      children: []
      dependencies:
        - logging
      exports:
        - App
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "App.eido", """
      class App {
        behavior operations {
          function run() {
            Logging.operations.write("ok");
          }
        }
      }
    """)

    check checkModule(root).success

  test "unexported dependency implementation is invisible":
    let root = freshModuleDir("private_dep")
    defer: removeDir(root)
    createDir(root / "logging")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources:
        - Main.eido
      children:
        logging: { path: logging }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", "function main() {}")
    writeFile(root / "logging" / "module.yaml", """
      module: logging
      sources:
        - Secret.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "logging" / "Secret.eido", """
      class Secret {
        behavior operations {
          function touch() {}
        }
      }
    """)
    writeFile(root / "app" / "module.yaml", """
      module: app
      sources:
        - App.eido
      children: []
      dependencies:
        - logging
      exports:
        - App
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "App.eido", """
      class App {
        behavior operations {
          function run() { Secret.operations.touch(); }
        }
      }
    """)

    check not checkModule(root).success

  test "rejects exporting a concrete instance class":
    let root = freshModuleDir("instance_export")
    defer: removeDir(root)

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Main.eido
        - Stateful.eido
      children: []
      dependencies: []
      exports:
        - Stateful
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", "function main() {}")
    writeFile(root / "Stateful.eido", """
      class Stateful {
        behavior operations {
          Int count;
          function read() returns Int { return self.operations.count; }
        }
      }
    """)

    check not checkModule(root).success

  test "parent dependencies propagate downward to children":
    let root = freshModuleDir("dep_propagation")
    defer: removeDir(root)
    createDir(root / "logging")
    createDir(root / "payments")
    createDir(root / "payments" / "processor")

    writeFile(root / "module.yaml", """
      module: shop
      sources:
        - Main.eido
      children:
        logging: { path: logging }
        payments: { path: payments }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", "function main() {}")

    writeFile(root / "logging" / "module.yaml", """
      module: logging
      sources:
        - Logging.eido
      children: []
      dependencies: []
      exports:
        - Logging
      provides: {}
      adopts: []
    """)
    writeFile(root / "logging" / "Logging.eido", """
      class Logging { behavior operations { function write(String value) {} } }
    """)

    writeFile(root / "payments" / "module.yaml", """
      module: payments
      sources:
        - Payments.eido
      children:
        processor: { path: processor }
      dependencies:
        - logging
      exports:
        - Payments
      provides: {}
      adopts:
        - processor.Processor
    """)
    writeFile(root / "payments" / "Payments.eido", """
      class Payments { behavior operations { function run() { Processor.operations.run(); } } }
    """)

    writeFile(root / "payments" / "processor" / "module.yaml", """
      module: processor
      sources:
        - Processor.eido
      children: []
      dependencies: []
      exports:
        - Processor
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "processor" / "Processor.eido", """
      class Processor {
        behavior operations {
          function run() { Logging.operations.write("processor"); }
        }
      }
    """)

    check checkModule(root).success

  test "child export reaches sibling only after explicit parent adoption":
    let root = freshModuleDir("adoption")
    defer: removeDir(root)
    createDir(root / "left")
    createDir(root / "right")

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children:
        left: { path: left }
        right: { path: right }
      dependencies: []
      exports: []
      provides: {}
      adopts:
        - left.LeftApi
    """)
    writeFile(root / "Main.eido", "function main() {}")

    writeFile(root / "left" / "module.yaml", """
      module: left
      sources:
        - LeftApi.eido
      children: []
      dependencies: []
      exports:
        - LeftApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "left" / "LeftApi.eido", """
      class LeftApi { behavior operations { function value() returns Int { return 42; } } }
    """)

    writeFile(root / "right" / "module.yaml", """
      module: right
      sources:
        - RightApi.eido
      children: []
      dependencies: []
      exports:
        - RightApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "right" / "RightApi.eido", """
      class RightApi {
        behavior operations {
          function run() returns Int { return LeftApi.operations.value(); }
        }
      }
    """)

    check checkModule(root).success

  test "child export does not propagate upward or sideways without adoption":
    let root = freshModuleDir("no_adoption")
    defer: removeDir(root)
    createDir(root / "left")
    createDir(root / "right")

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children:
        left: { path: left }
        right: { path: right }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", "function main() {}")

    writeFile(root / "left" / "module.yaml", """
      module: left
      sources:
        - LeftApi.eido
      children: []
      dependencies: []
      exports:
        - LeftApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "left" / "LeftApi.eido", """
      class LeftApi { behavior operations { function value() returns Int { return 42; } } }
    """)

    writeFile(root / "right" / "module.yaml", """
      module: right
      sources:
        - RightApi.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "right" / "RightApi.eido", """
      class RightApi {
        behavior operations {
          function run() returns Int { return LeftApi.operations.value(); }
        }
      }
    """)

    check not checkModule(root).success

  test "parent may explicitly re-export a child static API":
    let root = freshModuleDir("child_reexport")
    defer: removeDir(root)
    createDir(root / "payments")
    createDir(root / "payments" / "facade")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources:
        - Main.eido
      children:
        payments: { path: payments }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", "function main() {}")

    writeFile(root / "payments" / "module.yaml", """
      module: payments
      sources: []
      children:
        facade: { path: facade }
      dependencies: []
      exports:
        - facade.ChildApi
      provides: {}
      adopts: []
    """)

    writeFile(root / "payments" / "facade" / "module.yaml", """
      module: facade
      sources:
        - ChildApi.eido
      children: []
      dependencies: []
      exports:
        - ChildApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "facade" / "ChildApi.eido", """
      class ChildApi { behavior operations { function value() returns Int { return 42; } } }
    """)

    writeFile(root / "app" / "module.yaml", """
      module: app
      sources:
        - App.eido
      children: []
      dependencies:
        - payments
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "App.eido", """
      class App {
        behavior operations {
          function run() returns Int { return ChildApi.operations.value(); }
        }
      }
    """)

    check checkModule(root).success

  test "parent-owned interface is implemented by declared child provider":
    let root = freshModuleDir("interface_provider")
    defer: removeDir(root)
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
          function value() returns Int { return self.operations.stored; }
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

    check checkModule(root).success

  test "unrelated module cannot implement a closed interface":
    let root = freshModuleDir("closed_interface")
    defer: removeDir(root)
    createDir(root / "payments")
    createDir(root / "plugin")

    writeFile(root / "module.yaml", """
      module: shop
      sources:
        - Main.eido
      children:
        payments: { path: payments }
        plugin: { path: plugin }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", "function main() {}")

    writeFile(root / "payments" / "module.yaml", """
      module: payments
      sources:
        - PaymentService.eido
      children: []
      dependencies: []
      exports:
        - PaymentService
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "PaymentService.eido", """
      interface PaymentService {
        function value() returns Int;
      }
    """)

    writeFile(root / "plugin" / "module.yaml", """
      module: plugin
      sources:
        - Fake.eido
      children: []
      dependencies:
        - payments
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "plugin" / "Fake.eido", """
      class Fake implements PaymentService {
        behavior operations {
          function value() returns Int {
            return 1;
          }
        }
      }
    """)

    check not checkModule(root).success

  test "external implementation is explicit, owner-authorized and not external extension":
    let root = freshModuleDir("external_implementation")
    defer: removeDir(root)
    createDir(root / "contracts")
    createDir(root / "plugin")
    writeFile(root / "module.yaml", """
      module: app
      sources: []
      children:
        contracts: { path: contracts }
        plugin: { path: plugin }
      dependencies: []
      exports: []
    """)
    let ownerPath = root / "contracts" / "module.yaml"
    let ownerManifest = """
      module: contracts
      sources:
        - Base.eido
        - Extended.eido
        - Factory.eido
      exports:
        - Extended
        - Base
        - Factory
    """
    writeFile(root / "contracts" / "Base.eido", """
      interface Base {
        function value() returns Int;
      }
    """)
    writeFile(root / "contracts" / "Extended.eido", """
      interface Extended extends Base {
        function other() returns Int;
      }
    """)
    writeFile(root / "contracts" / "Factory.eido", "class Factory { behavior operations { function value() returns Int { return 1; } } }")
    let pluginPath = root / "plugin" / "module.yaml"
    let pluginManifest = """
      module: plugin
      sources:
        - Main.eido
        - Impl.eido
      dependencies:
        - contracts
      exports: []
    """
    writeFile(pluginPath, pluginManifest)
    writeFile(root / "plugin" / "Main.eido", "function main() {}")
    let implPath = root / "plugin" / "Impl.eido"
    let implementation = """
      class Impl implements Extended {
        behavior operations {
          Int stored;
          function value() returns Int { return self.operations.stored; }
          function other() returns Int { return self.operations.stored + 1; }
        }
      }
    """
    writeFile(implPath, implementation)
    # Append at the same indentation as the manifest's existing keys.
    template ownerPermission(entries: string) =
      writeFile(ownerPath, ownerManifest.strip(leading = false) & "\n      allowsExternalImplementation:\n" & entries)
    template rejects(expectedMessage: string) =
      block:
        let checked = checkModule(root)
        check not checked.success
        if checked.diagnostics.len > 0:
          check expectedMessage in checked.diagnostics[0].message
    ownerPermission("        - Extended\n")
    rejects("closed interface 'Base'")
    ownerPermission("        - Extended\n        - Base\n")
    check checkModule(root).success
    writeFile(implPath, "interface Impl extends Extended { function extra() returns Int; }")
    writeFile(pluginPath, pluginManifest.replace("exports: []", "exports:\n        - Impl"))
    rejects("cannot extend closed interface")
    writeFile(implPath, implementation)
    writeFile(pluginPath, pluginManifest.replace("dependencies:\n        - contracts", "dependencies: []"))
    rejects("Extended")
    writeFile(pluginPath, pluginManifest.strip(leading = false) & "\n      allowsExternalImplementation:\n        - Extended\n")
    rejects("interface owned by the module")
    writeFile(pluginPath, pluginManifest)
    ownerPermission("        - Factory\n")
    rejects("interface owned by the module")
    ownerPermission("        - Missing\n")
    rejects("interface owned by the module")
    ownerPermission("        - Extended\n        - Extended\n")
    rejects("duplicate allowsExternalImplementation")
    writeFile(ownerPath, ownerManifest.replace("        - Extended\n", "").strip(leading = false) &
      "\n      allowsExternalImplementation:\n        - Extended\n")
    rejects("requires an explicitly exported interface")
    # Base is visible through Extended's inherited contract, but its owner
    # must explicitly export Base before granting external implementation.
    writeFile(ownerPath, ownerManifest.replace("        - Base\n", "").strip(leading = false) &
      "\n      allowsExternalImplementation:\n        - Extended\n        - Base\n")
    rejects("requires an explicitly exported interface")

  test "provides requires an implementation in the declared provider subtree":
    let root = freshModuleDir("missing_provider")
    defer: removeDir(root)
    createDir(root / "processor")

    writeFile(root / "module.yaml", """
      module: payments
      sources:
        - PaymentService.eido
        - Main.eido
      children:
        processor: { path: processor }
      dependencies: []
      exports: []
      provides:
        PaymentService:
          by: processor
      adopts: []
    """)
    writeFile(root / "PaymentService.eido", """
      interface PaymentService {
        function value() returns Int;
      }
    """)
    writeFile(root / "Main.eido", "function main() {}")

    writeFile(root / "processor" / "module.yaml", """
      module: processor
      sources:
        - Empty.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "processor" / "Empty.eido", "class Empty {}")

    check not checkModule(root).success


  test "stateful class cannot be an explicit export root":
    let root = freshModuleDir("public_class")
    defer: removeDir(root)

    writeFile(root / "module.yaml", """
      module: model
      sources:
        - Account.eido
        - Main.eido
      children: []
      dependencies: []
      exports:
        - Account
      provides: {}
      adopts: []
    """)
    writeFile(root / "Account.eido", """
      class Account {
        behavior operations {
          Int balance;
          function doubled() returns Int { return self.operations.balance * 2; }
        }
      }
    """)
    writeFile(root / "Main.eido", "function main() {}")

    check not checkModule(root).success

  test "exported interface makes class signature types public automatically":
    let root = freshModuleDir("interface_class_closure")
    defer: removeDir(root)
    createDir(root / "payments")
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
      children: []
      dependencies: []
      exports:
        - PaymentService
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "PaymentRequest.eido", """
      class PaymentRequest {
        behavior operations {
          Int amount;
          function doubled() returns Int { return self.operations.amount * 2; }
        }
      }
    """)
    writeFile(root / "payments" / "PaymentResult.eido", "class PaymentResult { behavior operations { Int code; } }")
    writeFile(root / "payments" / "PaymentService.eido", """
      interface PaymentService {
        function pay(PaymentRequest request) returns PaymentResult;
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
        return request.operations.doubled();
      }
    """)

    check checkModule(root).success

  test "static export closure is transitive through stateful class surfaces":
    let root = freshModuleDir("transitive_class_closure")
    defer: removeDir(root)
    createDir(root / "api")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        api: { path: api }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)

    writeFile(root / "api" / "module.yaml", """
      module: api
      sources:
        - Detail.eido
        - Payload.eido
        - Envelope.eido
        - PublicApi.eido
      children: []
      dependencies: []
      exports:
        - PublicApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "api" / "Detail.eido", """
      class Detail {
        behavior operations {
          Int value;
          function read() returns Int { return self.operations.value; }
        }
      }
    """)
    writeFile(root / "api" / "Payload.eido", """
      class Payload {
        behavior operations {
          Detail detail;
          function createDetail(Int value) returns Detail {
            return Detail { operations.value = value; };
          }
        }
      }
    """)
    writeFile(root / "api" / "Envelope.eido", "class Envelope { behavior operations { Payload payload; } }")
    writeFile(root / "api" / "PublicApi.eido", """
      class PublicApi {
        behavior operations {
          function envelope() returns Envelope {
            return Envelope {
              operations.payload = Payload { operations.detail = Detail { operations.value = 42; }; };
            };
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
        - api
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        var detail = Detail { operations.value = 42; };
        return detail.operations.read();
      }
    """)

    check checkModule(root).success

  test "class not reachable from exported API remains module internal":
    let root = freshModuleDir("private_unreachable_class")
    defer: removeDir(root)
    createDir(root / "api")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        api: { path: api }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)

    writeFile(root / "api" / "module.yaml", """
      module: api
      sources:
        - PublicApi.eido
        - InternalThing.eido
      children: []
      dependencies: []
      exports:
        - PublicApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "api" / "PublicApi.eido", """
      class PublicApi {
        behavior operations {
          function value() returns Int { return 1; }
        }
      }
    """)
    writeFile(root / "api" / "InternalThing.eido", "class InternalThing { behavior operations { Int value; } }")

    writeFile(root / "app" / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children: []
      dependencies:
        - api
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        var hidden = InternalThing { operations.value = 42; };
        return hidden.value;
      }
    """)

    check not checkModule(root).success

  test "static export exposes returned implementation and its interface through API closure":
    let root = freshModuleDir("implemented_interface_closure")
    defer: removeDir(root)
    createDir(root / "model")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        model: { path: model }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)

    writeFile(root / "model" / "module.yaml", """
      module: model
      sources:
        - Readable.eido
        - PublicValue.eido
        - PublicApi.eido
      children: []
      dependencies: []
      exports:
        - PublicApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "model" / "Readable.eido", """
      interface Readable {
        function read() returns Int;
      }
    """)
    writeFile(root / "model" / "PublicValue.eido", """
      class PublicValue implements Readable {
        behavior operations {
          Int value;
          function read() returns Int { return self.operations.value; }
        }
      }
    """)
    writeFile(root / "model" / "PublicApi.eido", """
      class PublicApi {
        behavior operations {
          function create() returns PublicValue {
            return PublicValue { operations.value = 42; };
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
        - model
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        return readValue(PublicApi.operations.create());
      }
    """)
    writeFile(root / "app" / "Functions.eido", """
      function readValue(Readable item) returns Int {
        return item.read();
      }
    """)

    check checkModule(root).success

  test "adopt propagates full transitive class closure to sibling modules":
    let root = freshModuleDir("adopted_class_closure")
    defer: removeDir(root)
    createDir(root / "left")
    createDir(root / "right")

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children:
        left: { path: left }
        right: { path: right }
      dependencies: []
      exports: []
      provides: {}
      adopts:
        - left.LeftApi
    """)
    writeFile(root / "Main.eido", "function main() {}")

    writeFile(root / "left" / "module.yaml", """
      module: left
      sources:
        - Detail.eido
        - LeftApi.eido
      children: []
      dependencies: []
      exports:
        - LeftApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "left" / "Detail.eido", "class Detail { behavior operations { Int value; } }")
    writeFile(root / "left" / "LeftApi.eido", """
      class LeftApi {
        behavior operations {
          function makeDetail() returns Detail {
            return Detail { operations.value = 42; };
          }
        }
      }
    """)

    writeFile(root / "right" / "module.yaml", """
      module: right
      sources:
        - Right.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "right" / "Right.eido", """
      class Right {
        behavior operations {
          function value() returns Int {
            var detail = Detail { operations.value = 42; };
            return detail.operations.value;
          }
        }
      }
    """)

    check checkModule(root).success

  test "public API closure follows nested generic type arguments":
    let root = freshModuleDir("generic_api_closure")
    defer: removeDir(root)
    createDir(root / "api")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        api: { path: api }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)

    writeFile(root / "api" / "module.yaml", """
      module: api
      sources:
        - Detail.eido
        - Box.eido
        - PublicApi.eido
      children: []
      dependencies: []
      exports:
        - PublicApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "api" / "Detail.eido", "class Detail { behavior operations { Int value; } }")
    writeFile(root / "api" / "Box.eido", "class Box<T> { behavior operations { T value; } }")
    writeFile(root / "api" / "PublicApi.eido", """
      class PublicApi {
        behavior operations {
          function detailBox() returns Box<Detail> {
            return Box<Detail> { operations.value = Detail { operations.value = 42; }; };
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
        - api
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        var detail = Detail { operations.value = 42; };
        return detail.operations.value;
      }
    """)

    check checkModule(root).success

  test "public API re-exposes a reachable dependency class through closure":
    let root = freshModuleDir("dependency_api_reexport")
    defer: removeDir(root)
    createDir(root / "core")
    createDir(root / "api")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        core: { path: core }
        api: { path: api }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)

    writeFile(root / "core" / "module.yaml", """
      module: core
      sources:
        - Money.eido
        - InternalPublicCoreType.eido
        - CoreApi.eido
      children: []
      dependencies: []
      exports:
        - CoreApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "core" / "Money.eido", "class Money { behavior operations { Int cents; } }")
    writeFile(root / "core" / "InternalPublicCoreType.eido", "class InternalPublicCoreType { behavior operations { Int marker; } }")
    writeFile(root / "core" / "CoreApi.eido", """
      class CoreApi {
        behavior operations {
          function money(Int cents) returns Money {
            return Money { operations.cents = cents; };
          }
          function internal(Int marker) returns InternalPublicCoreType {
            return InternalPublicCoreType { operations.marker = marker; };
          }
        }
      }
    """)

    writeFile(root / "api" / "module.yaml", """
      module: api
      sources:
        - PaymentRequest.eido
        - PaymentApi.eido
      children: []
      dependencies:
        - core
      exports:
        - PaymentApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "api" / "PaymentRequest.eido", "class PaymentRequest { behavior operations { Money amount; } }")
    writeFile(root / "api" / "PaymentApi.eido", """
      class PaymentApi {
        behavior operations {
          function request(Money amount) returns PaymentRequest {
            return PaymentRequest { operations.amount = ref amount; };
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
        - api
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        var money = Money { operations.cents = 42; };
        return money.operations.cents;
      }
    """)

    check checkModule(root).success

  test "dependency APIs not reachable through public closure remain non-transitive":
    let root = freshModuleDir("dependency_api_nontransitive")
    defer: removeDir(root)
    createDir(root / "core")
    createDir(root / "api")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        core: { path: core }
        api: { path: api }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)

    writeFile(root / "core" / "module.yaml", """
      module: core
      sources:
        - Money.eido
        - Other.eido
        - CoreApi.eido
      children: []
      dependencies: []
      exports:
        - CoreApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "core" / "Money.eido", "class Money { behavior operations { Int cents; } }")
    writeFile(root / "core" / "Other.eido", "class Other { behavior operations { Int value; } }")
    writeFile(root / "core" / "CoreApi.eido", """
      class CoreApi {
        behavior operations {
          function money(Int cents) returns Money {
            return Money { operations.cents = cents; };
          }
          function other(Int value) returns Other {
            return Other { operations.value = value; };
          }
        }
      }
    """)

    writeFile(root / "api" / "module.yaml", """
      module: api
      sources:
        - PaymentRequest.eido
        - PaymentApi.eido
      children: []
      dependencies:
        - core
      exports:
        - PaymentApi
      provides: {}
      adopts: []
    """)
    writeFile(root / "api" / "PaymentRequest.eido", "class PaymentRequest { behavior operations { Money amount; } }")
    writeFile(root / "api" / "PaymentApi.eido", """
      class PaymentApi {
        behavior operations {
          function request(Money amount) returns PaymentRequest {
            return PaymentRequest { operations.amount = ref amount; };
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
        - api
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        var other = Other { operations.value = 42; };
        return other.value;
      }
    """)

    check not checkModule(root).success

  test "duplicate local class names are legal in different modules":
    let root = freshModuleDir("duplicate_local_names")
    defer: removeDir(root)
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
      children: []
      dependencies: []
      exports:
        - Result
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "Result.eido", """
      class Result {
        behavior operations {
          function value() returns Int { return 42; }
        }
      }
    """)

    writeFile(root / "users" / "module.yaml", """
      module: users
      sources:
        - Result.eido
      children: []
      dependencies: []
      exports:
        - Result
      provides: {}
      adopts: []
    """)
    writeFile(root / "users" / "Result.eido", """
      class Result {
        behavior operations {
          function value() returns Int { return 7; }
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
        return Result.operations.value();
      }
    """)

    check checkModule(root).success

  test "unqualified duplicate visible names are ambiguous":
    let root = freshModuleDir("ambiguous_visible_name")
    defer: removeDir(root)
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
      children: []
      dependencies: []
      exports:
        - Result
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "Result.eido", "class Result {}")

    writeFile(root / "users" / "module.yaml", """
      module: users
      sources:
        - Result.eido
      children: []
      dependencies: []
      exports:
        - Result
      provides: {}
      adopts: []
    """)
    writeFile(root / "users" / "Result.eido", "class Result {}")

    writeFile(root / "app" / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children: []
      dependencies:
        - payments
        - users
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() {
        var outcome = Result {};
      }
    """)

    check not checkModule(root).success

  test "qualified duplicate visible names disambiguate":
    let root = freshModuleDir("qualified_visible_name")
    defer: removeDir(root)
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
      children: []
      dependencies: []
      exports:
        - Result
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "Result.eido", """
      class Result {
        behavior operations {
          function value() returns Int { return 20; }
        }
      }
    """)

    writeFile(root / "users" / "module.yaml", """
      module: users
      sources:
        - Result.eido
      children: []
      dependencies: []
      exports:
        - Result
      provides: {}
      adopts: []
    """)
    writeFile(root / "users" / "Result.eido", """
      class Result {
        behavior operations {
          function value() returns Int { return 22; }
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
        - users
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        return payments.Result.operations.value() + users.Result.operations.value();
      }
    """)

    check checkModule(root).success

  test "qualified class path disambiguates static calls":
    let root = freshModuleDir("qualified_static_call")
    defer: removeDir(root)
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
        - Factory.eido
      children: []
      dependencies: []
      exports:
        - Factory
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "Factory.eido", """
      class Factory {
        behavior operations {
          function value() returns Int { return 20; }
        }
      }
    """)

    writeFile(root / "users" / "module.yaml", """
      module: users
      sources:
        - Factory.eido
      children: []
      dependencies: []
      exports:
        - Factory
      provides: {}
      adopts: []
    """)
    writeFile(root / "users" / "Factory.eido", """
      class Factory {
        behavior operations {
          function value() returns Int { return 22; }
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
        - users
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        return payments.Factory.operations.value() + users.Factory.operations.value();
      }
    """)

    check checkModule(root).success

  test "same-module nominal shadows same-named dependency API":
    let root = freshModuleDir("local_shadow")
    defer: removeDir(root)
    createDir(root / "payments")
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
        - Result.eido
      children: []
      dependencies: []
      exports:
        - Result
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "Result.eido", """
      class Result {
        behavior operations {
          function remote() returns Int { return 1; }
        }
      }
    """)

    writeFile(root / "app" / "module.yaml", """
      module: app
      sources:
        - Main.eido
        - Result.eido
      children: []
      dependencies:
        - payments
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", """
      function main() returns Int {
        var outcome = Result { operations.local = 42; };
        return outcome.operations.local;
      }
    """)
    writeFile(root / "app" / "Result.eido", """
      class Result { behavior operations { Int local; } }
    """)

    check checkModule(root).success

  test "same top-level function name is legal in different modules":
    let root = freshModuleDir("duplicate_function_names")
    defer: removeDir(root)
    createDir(root / "left")
    createDir(root / "right")
    createDir(root / "app")

    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        left: { path: left }
        right: { path: right }
        app: { path: app }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)

    writeFile(root / "left" / "module.yaml", """
      module: left
      sources:
        - Helpers.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "left" / "Helpers.eido", """
      function helper() returns Int { return 1; }
    """)

    writeFile(root / "right" / "module.yaml", """
      module: right
      sources:
        - Helpers.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "right" / "Helpers.eido", """
      function helper() returns Int { return 2; }
    """)

    writeFile(root / "app" / "module.yaml", """
      module: app
      sources:
        - Main.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "app" / "Main.eido", "function main() {}")

    check checkModule(root).success

  test "normal module source allows only one outermost nominal declaration":
    let root = freshModuleDir("one_nominal_per_file")
    defer: removeDir(root)

    writeFile(root / "module.yaml", """
      module: app
      sources:
        - Domain.eido
      children: []
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(
      root / "Domain.eido",
      "class Account {} interface Repository { function save(); }"
    )

    let result = checkModule(root)
    check not result.success
    check "only one non-function top-level declaration" in result.diagnostics[0].message

test "module contracts resolve same-module helper functions":
  # Given
  let root = freshModuleDir("contract_helper")
  defer: removeDir(root)
  writeFile(root / "module.yaml", """
    module: shop
    sources:
      - Main.eido
      - Functions.eido
    children: []
    dependencies: []
    exports: []
    provides: {}
    adopts: []
  """)
  writeFile(root / "Main.eido", """
    function main() { checked(1); }
  """)
  writeFile(root / "Functions.eido", """
    function valid(Int value) returns Bool {
      return value > 0;
    }

    function checked(Int value) {
      require { valid(value); }
    }
  """)

  # When
  let checked = checkModule(root)

  # Then
  check checked.success


test "module interface contracts resolve self and propagate into provider implementation":
  let root = freshModuleDir("interface_contracts")
  defer: removeDir(root)

  writeFile(root / "module.yaml", """
    module: payments
    sources:
      - PaymentService.eido
      - PaymentImpl.eido
      - Main.eido
    children: []
    dependencies: []
    exports:
      - PaymentService
    provides: {}
    adopts: []
  """)
  writeFile(root / "PaymentService.eido", """
    interface PaymentService {
      function available() returns Int;
      function pay(Int amount) returns Int {
        require { amount > 0; amount <= self.available(); }
        ensure { result >= 0; }
      }
    }
  """)
  writeFile(root / "PaymentImpl.eido", """
    class PaymentImpl implements PaymentService {
      behavior operations {
        Int balance;
        function available() returns Int { return self.operations.balance; }
        function pay(Int amount) returns Int {
          set self.operations.balance = self.operations.balance - amount;
          return self.operations.balance;
        }
      }
    }
  """)
  writeFile(root / "Main.eido", "function main() {}")

  check checkModule(root).success

suite "File-local import architecture":
  test "imports resolve file-local names without creating architectural access":
    let root = freshModuleDir("imports")
    defer: removeDir(root)
    for child in ["left", "right", "app"]:
      createDir(root / child)
    writeFile(root / "module.yaml", """
      module: shop
      sources: []
      children:
        left: { path: left }
        right: { path: right }
        app: { path: app }
    """)
    for child in ["left", "right"]:
      writeFile(root / child / "module.yaml", "module: " & child &
        "\nsources:\n  - Result.eido\n  - Secret.eido\nexports:\n  - Result\n")
      writeFile(root / child / "Result.eido", "class Result { behavior operations { function value() returns Int { return 1; } } }")
      writeFile(root / child / "Secret.eido", "class Secret {}")
    let manifest = root / "app" / "module.yaml"
    let appManifest = """
      module: app
      sources:
        - Main.eido
        - Other.eido
      dependencies:
        - left
        - right
      exports:
        - Other
    """
    writeFile(manifest, appManifest)
    let mainPath = root / "app" / "Main.eido"
    let otherPath = root / "app" / "Other.eido"
    let mainSource = "import shop.left.Result;\nfunction main() returns Int { return Result.operations.value(); }"
    let otherSource = "import shop.right.Result;\nclass Other { behavior operations { function create() returns Result { return Result {}; } } }"
    writeFile(mainPath, mainSource)
    writeFile(otherPath, otherSource)
    check checkModule(root).success
    template rejectImport(expected: string) =
      block:
        let checked = checkModule(root)
        check not checked.success
        if checked.diagnostics.len > 0:
          check expected in checked.diagnostics[0].message
    writeFile(mainPath, "import shop.left.Result; import shop.right.Result; function main() {}")
    rejectImport("duplicate or conflicting import")
    writeFile(mainPath, "import shop.left.Missing; function main() {}")
    rejectImport("unknown imported type")
    writeFile(mainPath, "function main() {} import shop.left.Result;")
    rejectImport("imports must precede")
    writeFile(mainPath, "import shop.left.*; function main() {}")
    rejectImport("expected identifier")
    writeFile(mainPath, "import shop.left.Secret; function main() {}")
    rejectImport("cannot import")
    writeFile(mainPath, mainSource)
    writeFile(otherPath, "import shop.left.Secret; class Other { behavior operations { function create() returns Secret { return Secret {}; } } }")
    rejectImport("cannot import")
    writeFile(otherPath, "import shop.left.Secret; class Other { behavior operations { function create() returns left.Secret { return left.Secret {}; } } }")
    rejectImport("cannot import")
    writeFile(otherPath, otherSource)
    writeFile(manifest, appManifest.replace("        - left\n", ""))
    rejectImport("cannot import")
    writeFile(manifest, appManifest)
    writeFile(otherPath, "class Other { behavior operations { function create() returns Result { return Result {}; } } }")
    rejectImport("ambiguous type")
    writeFile(otherPath, otherSource)
    check checkModule(root).success

suite "Internal directory architecture":
  test "layout configuration suffix qualifiers require local directory adoption":
    let root = freshModuleDir("directory_layout_config")
    defer: removeDir(root)
    createDir(root / "child" / "config")
    writeFile(root / "module.yaml", "module: app\nsources: [Main.eido]\nchildren:\n  child: { path: child }\n")
    writeFile(root / "Main.eido", "function main() {}")
    writeFile(root / "child" / "module.yaml", "module: child\nsources: [.]\n")
    writeFile(root / "child" / "config" / "Config.eido", "class Config { behavior operations { function configure() { LayoutPolicy.select(\"Data\", \"Compact\"); } } }")
    writeFile(root / "child" / "config" / "Data.eido", "class Data { behavior operations { Int number; } }")
    writeFile(root / "child" / "config" / "Compact.eido", "layout Compact for Data { var shape = Layout.operations.create(); shape.operations.field(\"number\"); return shape; }")
    writeFile(root / "child" / "Selection.eido", "child.Config.operations.configure();")
    let denied = checkModule(root)
    check not denied.success
    if not denied.success: check "config.Config" in denied.diagnostics[0].message
    writeFile(root / "child" / "module.yaml", "module: child\nsources: [.]\nadopts: [config.Config]\n")
    check checkModule(root).success

  test "same subtree is unrestricted but cross-directory references require adoption":
    let root = freshModuleDir("directory_adoption")
    defer: removeDir(root)
    for dir in ["data/nested", "logic/options", "logic/results", "other"]:
      createDir(root / dir)
    writeFile(root / "module.yaml", "module: app\nsources: [.]\n")
    writeFile(root / "Main.eido", "function main() {}")
    writeFile(root / "data/nested/Value.eido", "class Value { behavior operations { Int number; } }")
    writeFile(root / "logic/options/First.eido", "class First { behavior operations { function value() returns Int { return Second.operations.value(); } } }")
    writeFile(root / "logic/results/Second.eido", "class Second { behavior operations { function value() returns Int { return 1; } } }")
    check checkModule(root).success
    writeFile(root / "logic/options/First.eido", "class First { behavior operations { function value() returns Int { var v = Value { operations.number = 1; }; return v.operations.number; } } }")
    let denied = checkModule(root)
    check not denied.success
    if not denied.success: check "data.Value" in denied.diagnostics[0].message
    writeFile(root / "module.yaml", "module: app\nsources: [.]\nadopts: [data.Value]\n")
    writeFile(root / "other/Third.eido", "class Third { behavior operations { function value(Value v) returns Int { return v.operations.number; } } }")
    check checkModule(root).success
    writeFile(root / "module.yaml", "module: app\nsources: [.]\nadopts: [data.nested.Value]\n")
    check not checkModule(root).success

  test "imports, qualified names, exported types and generic references cannot bypass adoption":
    let root = freshModuleDir("directory_imports")
    defer: removeDir(root)
    createDir(root / "shared")
    writeFile(root / "module.yaml", "module: app\nsources: [.]\nexports: [Factory]\n")
    writeFile(root / "shared/Factory.eido", "class Factory { behavior operations { function value() returns Int { return 1; } } }")
    writeFile(root / "shared/Box.eido", "class Box<T> { behavior operations { T value; } }")
    for source in [
        "import app.Factory;\nfunction main() {}",
        "function main() returns Int { return app.Factory.operations.value(); }",
        "function main() returns Int { return Factory.operations.value(); }",
        "function main() returns Int { var b = Box<Int> { operations.value = 1; }; return b.operations.value; }"]:
      writeFile(root / "Main.eido", source)
      let denied = checkModule(root)
      check not denied.success
      if not denied.success: check "cross-directory access" in denied.diagnostics[0].message
    writeFile(root / "module.yaml", "module: app\nsources: [.]\nexports: [Factory]\nadopts: [shared.Factory, shared.Box]\n")
    writeFile(root / "Main.eido", "import app.Factory;\nfunction main() returns Int { var b = Box<Int> { operations.value = Factory.operations.value(); }; return b.operations.value; }")
    check checkModule(root).success

  test "root declarations, standalone functions and internal interfaces may be adopted":
    let root = freshModuleDir("directory_kinds")
    defer: removeDir(root)
    createDir(root / "logic")
    createDir(root / "contract")
    writeFile(root / "module.yaml", "module: app\nsources: [.]\nadopts: [contract.Value, logic.helper]\n")
    writeFile(root / "Root.eido", "class Root { behavior operations { function value() returns Int { return 7; } } }")
    writeFile(root / "Main.eido", "function main() returns Int { return helper(); }")
    writeFile(root / "contract/Value.eido", "interface Value { function value() returns Int; }")
    writeFile(root / "logic/Impl.eido", "class Impl implements Value { behavior operations { Int n; function value() returns Int { return self.operations.n + Root.operations.value(); } } }")
    writeFile(root / "logic/Functions.eido", "function helper() returns Int { var v = Impl { operations.n = 1; }; return v.operations.value(); }")
    let denied = checkModule(root)
    check not denied.success
    if not denied.success: check "adopts: Root" in denied.diagnostics[0].message
    writeFile(root / "module.yaml", "module: app\nsources: [.]\nadopts: [contract.Value, logic.helper, Root]\n")
    check checkModule(root).success

  test "inferred results and member access require authorization of the resolved type":
    let root = freshModuleDir("directory_inference")
    defer: removeDir(root)
    createDir(root / "data")
    writeFile(root / "module.yaml", "module: app\nsources: [.]\nadopts: [data.Factory]\n")
    writeFile(root / "data/Value.eido", "class Value { behavior operations { Int number; } }")
    writeFile(root / "data/Factory.eido", "class Factory { behavior operations { function create() returns Value { return Value { operations.number = 7; }; } } }")
    writeFile(root / "Main.eido", "function main() returns Int { var v = Factory.operations.create(); return v.operations.number; }")
    let denied = checkModule(root)
    check not denied.success
    if not denied.success: check "data.Value" in denied.diagnostics[0].message
    writeFile(root / "module.yaml", "module: app\nsources: [.]\nadopts: [data.Factory, data.Value]\n")
    check checkModule(root).success

  test "local adoption does not expose declarations to real child modules":
    let root = freshModuleDir("directory_private")
    defer: removeDir(root)
    createDir(root / "internal")
    createDir(root / "child")
    writeFile(root / "module.yaml", "module: app\nsources: [.]\nadopts: [internal.Secret]\nchildren:\n  child: { path: child }\n")
    writeFile(root / "Main.eido", "function main() returns Int { return Secret.operations.value(); }")
    writeFile(root / "internal/Secret.eido", "class Secret { behavior operations { function value() returns Int { return 1; } } }")
    writeFile(root / "child/module.yaml", "module: child\nsources: [.]\n")
    writeFile(root / "child/Consumer.eido", "class Consumer { behavior operations { function value() returns Int { return app.Secret.operations.value(); } } }")
    check not checkModule(root).success
    writeFile(root / "child/Consumer.eido", "class Consumer { behavior operations { function value() returns Int { return 1; } } }")
    check checkModule(root).success

  test "rejects unknown, misplaced and duplicate internal adoptions":
    let root = freshModuleDir("directory_adoption_errors")
    defer: removeDir(root)
    createDir(root / "data")
    writeFile(root / "Main.eido", "function main() {}")
    writeFile(root / "data/Value.eido", "class Value { behavior operations { Int number; } }")
    for adoption in ["data.Missing", "wrong.Value", "Value", "data.Value, data.Value"]:
      writeFile(root / "module.yaml", "module: app\nsources: [.]\nadopts: [" & adoption & "]\n")
      check not checkModule(root).success
