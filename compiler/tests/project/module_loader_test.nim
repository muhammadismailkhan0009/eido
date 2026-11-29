import std/[os, sequtils, strutils, unittest]
import project/model
import project/modules/loader
import source/source_unit
import stdlib/builtin_sources

## Documents the freshDir module helper behavior.
proc freshDir(name: string): string =
  result = getTempDir() / ("eido_module_" & name & "_" & $getCurrentProcessId())
  if dirExists(result):
    removeDir(result)
  createDir(result)

suite "Module project loading":
  test "loads explicit sources and canonical parent child identities":
    let root = freshDir("load")
    defer:
      removeDir(root)

    createDir(root / "payments")
    writeFile(root / "module.yaml", """
      module: shop
      sources:
        - Main.eido
      children:
        payments:
          path: payments
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", "function main() {}")
    writeFile(root / "Ignored.eido", "function ignored() {}")

    writeFile(root / "payments" / "module.yaml", """
      module: payments
      sources:
        - Payments.eido
      children: []
      dependencies: []
      exports:
        - Payments
      provides: {}
      adopts: []
    """)
    writeFile(root / "payments" / "Payments.eido", """
      class Payments {
        function version() returns Int { return 1; }
      }
    """)

    let project = loadModuleProject(root / "module.yaml", ptExecutable)

    check project.rootModule == "shop"
    check project.modules.len == 14
    check project.modules[0].canonicalName == "shop"
    check project.modules[1].canonicalName == "shop.payments"

    check project.modules[2].canonicalName == BuiltinStdlibModuleName
    check project.modules[2].name == "stdlib"
    check project.modules[2].manifestPath == BuiltinStdlibManifestPath
    check project.modules[2].sourcePaths.len == 0
    check project.modules[2].children == @[
      BuiltinProcessModuleName,
      BuiltinIoModuleName,
      BuiltinStorageModuleName,
      BuiltinCollectionsModuleName,
      BuiltinMemoryModuleName,
      BuiltinTextModuleName,
      BuiltinRuntimeModuleName,
      "eido.stdlib.network",
      "eido.stdlib.concurrency"
    ]
    check project.modules[2].exports == @[
      "process.Process",
      "io.Console",
      "storage.Storage",
      "storage.Alignment",
      "collections.Array",
      "collections.Arrays",
      "network.NetworkStatus",
      "network.Tcp", "network.TcpConnection", "network.TcpListener",
      "concurrency.AtomicInt",
      "concurrency.AtomicInts",
      "concurrency.AtomicBool",
      "concurrency.AtomicBools",
      "concurrency.TaskStatus",
      "concurrency.ExecutionRuntime",
      "concurrency.TaskResults",
      "concurrency.Task",
      "concurrency.Actions",
      "concurrency.TaskBody",
      "concurrency.TaskScope",
      "concurrency.ExecutionPolicy",
      "concurrency.Execution",
      "concurrency.ActionBody",
      "concurrency.Scopes",
      "concurrency.Tasks",
      "concurrency.ScopeBody",
      "concurrency.Runtimes",
      "concurrency.Mutex",
      "concurrency.Mutexes",
      "concurrency.Semaphore",
      "concurrency.Semaphores",
      "concurrency.Event",
      "concurrency.Events",
      "concurrency.Latch",
      "concurrency.Latches",
      "concurrency.Barrier",
      "concurrency.Barriers",
      "concurrency.Channel",
      "concurrency.Channels",
      "concurrency.Mapper", "concurrency.Combiner", "concurrency.Maps", "concurrency.Combinations"
    ]

    check project.modules[3].canonicalName == BuiltinProcessModuleName
    check project.modules[3].sourcePaths == @[BuiltinProcessSourcePath]
    check project.modules[4].canonicalName == BuiltinIoModuleName
    check project.modules[4].sourcePaths == @[BuiltinConsoleSourcePath]
    check project.modules[5].canonicalName == BuiltinStorageModuleName
    check project.modules[5].sourcePaths == @[
      BuiltinStorageSourcePath, BuiltinAlignmentSourcePath, BuiltinAlignedHeapBackingSourcePath
    ]
    check project.modules[5].exports == @["Storage", "Alignment"]
    check project.modules[5].dependencies.len == 0
    check BuiltinStorageModuleName in project.modules[7].dependencies
    check project.modules[6].canonicalName == BuiltinCollectionsModuleName
    check project.modules[6].sourcePaths == @[
      BuiltinArraySourcePath,
      BuiltinStorageArraySourcePath,
      BuiltinArraysSourcePath
    ]
    check project.modules[6].exports == @["Array", "Arrays"]
    check project.modules[7].canonicalName == BuiltinMemoryModuleName
    check project.modules[7].sourcePaths.len == 0
    check project.modules[7].children == @[
      BuiltinManagedGcModuleName,
      BuiltinRcModuleName
    ]
    check project.modules[8].canonicalName == BuiltinManagedGcModuleName
    check project.modules[8].sourcePaths == @[
      BuiltinMemoryValueRegistrySourcePath,
      BuiltinMemoryTypeRegistrySourcePath,
      BuiltinManagedHeapAllocatorSourcePath,
      BuiltinManagedIdentityIndexSourcePath,
      BuiltinManagedGcRuntimeSourcePath,
      BuiltinMemoryRuntimeSourcePath,
      "eido://stdlib/memory/managed/native_memory_local.eido"
    ]
    check project.modules[8].exports.len == 0
    check project.modules[8].policySources.len == 1
    check project.modules[8].policySources[0].entry == "policy.eido"
    check project.modules[8].policySources[0].path == BuiltinManagedPolicySourcePath
    check "MemoryPolicy.objectAcquire" in project.modules[8].policySources[0].text
    check project.modules[9].canonicalName == BuiltinRcModuleName
    check project.modules[9].sourcePaths == @[
      BuiltinRcValueRegistrySourcePath,
      BuiltinRcTypeRegistrySourcePath,
      BuiltinRcIdentityIndexSourcePath,
      BuiltinRcRuntimeSourcePath,
      BuiltinRcPolicyRuntimeSourcePath
    ]
    check project.modules[9].exports.len == 0
    check project.modules[9].policySources.len == 1
    check project.modules[9].policySources[0].entry == "policy.eido"
    check project.modules[9].policySources[0].path == BuiltinRcPolicySourcePath
    check "MemoryPolicy.objectAcquire" in project.modules[9].policySources[0].text
    check project.modules[10].canonicalName == BuiltinTextModuleName
    check project.modules[10].sourcePaths == @[BuiltinStringRuntimeSourcePath]
    check project.modules[10].exports.len == 0
    check project.modules[11].canonicalName == BuiltinRuntimeModuleName
    check project.modules[11].sourcePaths == @[BuiltinCopyRuntimeSourcePath]
    check project.modules[11].exports.len == 0

    check project.modules[12].canonicalName == "eido.stdlib.network"
    let networkPaths = @[
      "eido://stdlib/network/address/SocketAddress.eido",
      "eido://stdlib/network/providers/os/tcp/NativeSockets.eido",
      "eido://stdlib/network/providers/os/tcp/OsTcpConnection.eido",
      "eido://stdlib/network/providers/os/tcp/OsTcpListener.eido",
      "eido://stdlib/network/providers/os/tcp/SocketEndpoints.eido",
      "eido://stdlib/network/status/NetworkStatus.eido",
      "eido://stdlib/network/tcp/Tcp.eido",
      "eido://stdlib/network/tcp/TcpConnection.eido",
      "eido://stdlib/network/tcp/TcpListener.eido",
      "eido://stdlib/network/tcp/TransferOperations.eido",
      "eido://stdlib/network/tcp/options/TcpClientOptions.eido",
      "eido://stdlib/network/tcp/options/TcpConnectionOptions.eido",
      "eido://stdlib/network/tcp/options/TcpListenOptions.eido",
      "eido://stdlib/network/tcp/results/TcpConnectionResult.eido",
      "eido://stdlib/network/tcp/results/TcpListenerResult.eido",
      "eido://stdlib/network/tcp/results/TransferResult.eido"]
    check project.modules[12].sourcePaths == networkPaths
    check project.modules[12].exports == @["NetworkStatus", "Tcp", "TcpConnection", "TcpListener"]
    check project.modules[12].allowsExternalImplementation == @["TcpConnection", "TcpListener"]
    check project.modules[2].allowsExternalImplementation.len == 0
    check BuiltinStorageModuleName in project.modules[12].dependencies
    check BuiltinStdlibModuleName in project.modules[0].dependencies
    check project.modules[13].canonicalName == "eido.stdlib.concurrency"
    check project.modules[13].exports == @["AtomicInt", "AtomicInts", "AtomicBool", "AtomicBools", "TaskStatus", "ExecutionRuntime", "TaskResults", "Task", "Actions", "TaskBody", "TaskScope", "ExecutionPolicy", "Execution", "ActionBody", "Scopes", "Tasks", "ScopeBody", "Runtimes", "Mutex", "Mutexes", "Semaphore", "Semaphores", "Event", "Events", "Latch", "Latches", "Barrier", "Barriers", "Channel", "Channels", "Mapper", "Combiner", "Maps", "Combinations"]
    check BuiltinStorageModuleName in project.modules[13].dependencies
    check project.modules[13].sourcePaths == @[
      "eido://stdlib/concurrency/TaskStatus.eido",
      "eido://stdlib/concurrency/api/ActionBody.eido",
      "eido://stdlib/concurrency/api/Actions.eido",
      "eido://stdlib/concurrency/api/Combinations.eido",
      "eido://stdlib/concurrency/api/Combiner.eido",
      "eido://stdlib/concurrency/api/Execution.eido",
      "eido://stdlib/concurrency/api/ExecutionPolicy.eido",
      "eido://stdlib/concurrency/api/ExecutionRuntime.eido",
      "eido://stdlib/concurrency/api/Mapper.eido",
      "eido://stdlib/concurrency/api/Maps.eido",
      "eido://stdlib/concurrency/api/RuntimeOptions.eido",
      "eido://stdlib/concurrency/api/RuntimeResult.eido",
      "eido://stdlib/concurrency/api/Runtimes.eido",
      "eido://stdlib/concurrency/api/ScopeBody.eido",
      "eido://stdlib/concurrency/api/ScopeOptions.eido",
      "eido://stdlib/concurrency/api/Scopes.eido",
      "eido://stdlib/concurrency/api/Task.eido",
      "eido://stdlib/concurrency/api/TaskBody.eido",
      "eido://stdlib/concurrency/api/TaskOptions.eido",
      "eido://stdlib/concurrency/api/TaskResult.eido",
      "eido://stdlib/concurrency/api/TaskResults.eido",
      "eido://stdlib/concurrency/api/TaskScope.eido",
      "eido://stdlib/concurrency/api/TaskStartResult.eido",
      "eido://stdlib/concurrency/api/Tasks.eido",
      "eido://stdlib/concurrency/atomic/AtomicBool.eido",
      "eido://stdlib/concurrency/atomic/AtomicBools.eido",
      "eido://stdlib/concurrency/atomic/AtomicInt.eido",
      "eido://stdlib/concurrency/atomic/AtomicInts.eido",
      "eido://stdlib/concurrency/atomic/StorageAtomicBool.eido",
      "eido://stdlib/concurrency/atomic/StorageAtomicInt.eido",
      "eido://stdlib/concurrency/communication/Channel.eido",
      "eido://stdlib/concurrency/communication/ChannelEntry.eido",
      "eido://stdlib/concurrency/communication/ChannelQueue.eido",
      "eido://stdlib/concurrency/communication/ChannelRecord.eido",
      "eido://stdlib/concurrency/communication/ChannelState.eido",
      "eido://stdlib/concurrency/communication/Channels.eido",
      "eido://stdlib/concurrency/communication/ReceiveResult.eido",
      "eido://stdlib/concurrency/providers/NativeAtomics.eido",
      "eido://stdlib/concurrency/providers/NativeRuntimeIdentity.eido",
      "eido://stdlib/concurrency/providers/NativeScheduler.eido",
      "eido://stdlib/concurrency/providers/NativeSocketJobs.eido",
      "eido://stdlib/concurrency/providers/NativeSync.eido",
      "eido://stdlib/concurrency/providers/NativeTaskRunner.eido",
      "eido://stdlib/concurrency/providers/NativeWorkers.eido",
      "eido://stdlib/concurrency/providers/WorkerEntry.eido",
      "eido://stdlib/concurrency/scheduler/ActionTask.eido",
      "eido://stdlib/concurrency/scheduler/CombineTask.eido",
      "eido://stdlib/concurrency/scheduler/DedicatedSlot.eido",
      "eido://stdlib/concurrency/scheduler/ExecutionLink.eido",
      "eido://stdlib/concurrency/scheduler/ExecutionRegistry.eido",
      "eido://stdlib/concurrency/scheduler/MapTask.eido",
      "eido://stdlib/concurrency/scheduler/RejectedTask.eido",
      "eido://stdlib/concurrency/scheduler/RuntimeLink.eido",
      "eido://stdlib/concurrency/scheduler/RuntimeRegistry.eido",
      "eido://stdlib/concurrency/scheduler/RuntimeState.eido",
      "eido://stdlib/concurrency/scheduler/ScopeLink.eido",
      "eido://stdlib/concurrency/scheduler/ScopeRegistry.eido",
      "eido://stdlib/concurrency/scheduler/ScopeState.eido",
      "eido://stdlib/concurrency/scheduler/SocketJob.eido",
      "eido://stdlib/concurrency/scheduler/TaskCell.eido",
      "eido://stdlib/concurrency/scheduler/TaskDependency.eido",
      "eido://stdlib/concurrency/scheduler/TaskSubmission.eido",
      "eido://stdlib/concurrency/scheduler/TaskValues.eido",
      "eido://stdlib/concurrency/scheduler/WorkItem.eido",
      "eido://stdlib/concurrency/scheduler/WorkNode.eido",
      "eido://stdlib/concurrency/scheduler/WorkQueue.eido",
      "eido://stdlib/concurrency/scheduler/WorkerLoop.eido",
      "eido://stdlib/concurrency/synchronization/Barrier.eido",
      "eido://stdlib/concurrency/synchronization/Barriers.eido",
      "eido://stdlib/concurrency/synchronization/CountdownLatch.eido",
      "eido://stdlib/concurrency/synchronization/CyclicBarrier.eido",
      "eido://stdlib/concurrency/synchronization/Event.eido",
      "eido://stdlib/concurrency/synchronization/Events.eido",
      "eido://stdlib/concurrency/synchronization/Latch.eido",
      "eido://stdlib/concurrency/synchronization/Latches.eido",
      "eido://stdlib/concurrency/synchronization/LogicalMutex.eido",
      "eido://stdlib/concurrency/synchronization/ManualEvent.eido",
      "eido://stdlib/concurrency/synchronization/Mutex.eido",
      "eido://stdlib/concurrency/synchronization/Mutexes.eido",
      "eido://stdlib/concurrency/synchronization/PermitSemaphore.eido",
      "eido://stdlib/concurrency/synchronization/Semaphore.eido",
      "eido://stdlib/concurrency/synchronization/Semaphores.eido",
      "eido://stdlib/concurrency/synchronization/SyncWait.eido",
      "eido://stdlib/concurrency/task/TaskTransitions.eido"]
    check project.sources.len == 124
    check project.sources[0].moduleName == "shop"
    check project.sources[1].moduleName == "shop.payments"
    check project.sources[2].moduleName == BuiltinProcessModuleName
    check project.sources[3].moduleName == BuiltinIoModuleName
    for index in 4 .. 6:
      check project.sources[index].moduleName == BuiltinStorageModuleName
    for index in 7 .. 9:
      check project.sources[index].moduleName == BuiltinCollectionsModuleName
    for index in 10 .. 16:
      check project.sources[index].moduleName == BuiltinManagedGcModuleName
    for index in 17 .. 21:
      check project.sources[index].moduleName == BuiltinRcModuleName
    check project.sources[22].moduleName == BuiltinTextModuleName
    check project.sources[23].moduleName == BuiltinRuntimeModuleName
    for index in 0 .. 9:
      check project.sources[index].origin == soOrdinary
      check project.sources[index].runtimeCapability == lrcNone
    for index in 10 .. 21:
      check project.sources[index].origin == soMemoryPolicyRuntime
      check project.sources[index].runtimeCapability == lrcNone
    check project.sources[22].origin == soLanguageRuntime
    check project.sources[22].runtimeCapability == lrcString
    check project.sources[23].origin == soLanguageRuntime
    check project.sources[23].runtimeCapability == lrcClassCopy
    for index in 24 .. 39:
      check project.sources[index].moduleName == "eido.stdlib.network"
      check project.sources[index].origin == soOrdinary
      check project.sources[index].runtimeCapability == lrcNone
    for index in 40 ..< project.sources.len:
      check project.sources[index].moduleName == "eido.stdlib.concurrency"
      check project.sources[index].origin == soOrdinary
      check project.sources[index].runtimeCapability == lrcNone
    check project.sources.allIt(not it.path.endsWith("Ignored.eido"))

  test "rejects dependency cycles":
    let root = freshDir("cycle")
    defer:
      removeDir(root)

    createDir(root / "a")
    createDir(root / "b")
    writeFile(root / "module.yaml", """
      module: shop
      sources:
        - Main.eido
      children:
        a: { path: a }
        b: { path: b }
      dependencies: []
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "Main.eido", "function main() {}")

    writeFile(root / "a" / "module.yaml", """
      module: a
      sources:
        - A.eido
      children: []
      dependencies:
        - b
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "a" / "A.eido", "class A {}")

    writeFile(root / "b" / "module.yaml", """
      module: b
      sources:
        - B.eido
      children: []
      dependencies:
        - a
      exports: []
      provides: {}
      adopts: []
    """)
    writeFile(root / "b" / "B.eido", "class B {}")

    expect ValueError:
      discard loadModuleProject(root / "module.yaml", ptExecutable)

  test "directory sources discover deterministically without crossing manifests or policy roles":
    let root = freshDir("directory_sources")
    defer: removeDir(root)
    for dir in ["a/nested", "b", "child", "other"]:
      createDir(root / dir)
    writeFile(root / "module.yaml", "module: app\nsources: [.]\nchildren:\n  child: { path: child }\npolicySources: [policy.eido]\n")
    writeFile(root / "Main.eido", "function main() {}")
    writeFile(root / "a/nested/First.eido", "class First { Int value; }")
    writeFile(root / "b/Second.eido", "class Second { Int value; }")
    writeFile(root / "policy.eido", "function main() {}")
    writeFile(root / "b/ignore.txt", "not source")
    writeFile(root / "child/module.yaml", "module: child\nsources: [.]\n")
    writeFile(root / "child/Child.eido", "class Child { Int value; }")
    writeFile(root / "other/module.yaml", "module: other\nsources: [.]\n")
    writeFile(root / "other/Unregistered.eido", "class Unregistered { Int value; }")
    let project = loadModuleProject(root / "module.yaml", ptLibrary)
    check project.modules[0].sourcePaths == @[root / "Main.eido", root / "a/nested/First.eido", root / "b/Second.eido"]
    check project.modules[0].policySources.len == 1
    check project.modules[1].sourcePaths == @[root / "child/Child.eido"]
    check project.sources.allIt(not it.path.endsWith("Unregistered.eido"))

  test "rejects duplicate directory discovery and explicit child source registration":
    let root = freshDir("duplicate_directory_sources")
    defer: removeDir(root)
    createDir(root / "logic")
    writeFile(root / "Main.eido", "function main() {}")
    writeFile(root / "logic/Helper.eido", "class Helper { Int value; }")
    writeFile(root / "module.yaml", "module: app\nsources: [., logic]\n")
    expect ValueError:
      discard loadModuleProject(root / "module.yaml", ptExecutable)
    writeFile(root / "logic/module.yaml", "module: logic\nsources: [.]\n")
    writeFile(root / "module.yaml", "module: app\nsources: [Main.eido, logic/Helper.eido]\nchildren:\n  logic: { path: logic }\n")
    expect ValueError:
      discard loadModuleProject(root / "module.yaml", ptExecutable)

  test "a logical child may physically enclose its owning manifest":
    let root = freshDir("ancestor_child")
    defer: removeDir(root)
    createDir(root / "tests")
    writeFile(root / "module.yaml", "module: package\nsources: [.]\n")
    writeFile(root / "Package.eido", "class Package { Int value; }")
    writeFile(root / "tests/Main.eido", "function main() {}")
    let testsManifest = root / "tests/module.yaml"

    for sources in ["[Main.eido]", "[.]"]:
      writeFile(testsManifest,
        "module: tests\nsources: " & sources &
        "\nchildren:\n  package: { path: .. }\n")
      let project = loadModuleProject(testsManifest, ptExecutable)
      check project.modules[0].sourcePaths == @[root / "tests/Main.eido"]
      check project.modules[1].canonicalName == "tests.package"
      check project.modules[1].sourcePaths == @[root / "Package.eido"]

    # The exception permits only sources owned by the test manifest, not
    # directly claiming the enclosing package's implementation.
    writeFile(testsManifest,
      "module: tests\nsources: [Main.eido, ../Package.eido]\n" &
      "children:\n  package: { path: .. }\n")
    expect ValueError:
      discard loadModuleProject(testsManifest, ptExecutable)
