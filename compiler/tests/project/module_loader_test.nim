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
        behavior operations {
          function version() returns Int { return 1; }
        }
      }
    """)

    let project = loadModuleProject(root / "module.yaml", ptExecutable)

    check project.rootModule == "shop"
    check project.modules.len == 21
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
      "eido.stdlib.concurrency",
      "eido.stdlib.syntax",
      "eido.stdlib.resources",
      "eido.stdlib.filesystem",
      "eido.stdlib.numeric"
    ]
    check project.modules[2].exports == @[
      "process.Process",
      "resources.Resource",
      "resources.ResourceGroup",
      "resources.ResourceGroups",
      "resources.ResourceBody",
      "resources.Resources",
      "filesystem.Files",
      "filesystem.FileHandle",
      "filesystem.Paths",
      "filesystem.Directories",
      "filesystem.DirectoryHandle",
      "filesystem.TemporaryFiles",
      "io.Console",
      "io.Reader",
      "io.Writer",
      "io.Seekable",
      "io.RandomReader",
      "io.RandomWriter",
      "io.Flushable",
      "io.SeekOrigin",
      "io.IoStatus",
      "io.Streams",
      "io.ByteBuffer",
      "io.ByteBuffers",
      "io.MemoryStreams",
      "io.BufferedReaders",
      "io.BufferedWriter",
      "io.BufferedWriters",
      "storage.Storage",
      "storage.Alignment",
      "numeric.Convert",
      "numeric.Bits",
      "numeric.BitCast",
      "numeric.Rounding",
      "numeric.Int32",
      "numeric.UInt8",
      "numeric.UInt16",
      "numeric.UInt32",
      "numeric.UInt64",
      "numeric.Float32",
      "numeric.Hash",
      "numeric.Equality",
      "numeric.FlatValues",
      "collections.Array",
      "collections.Arrays",
      "collections.Map",
      "collections.MapCursor",
      "collections.Maps",
      "collections.HashMaps",
      "network.NetworkStatus",
      "network.Tcp",
      "network.TcpConnection",
      "network.TcpListener",
      "network.TcpStreams",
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
      "concurrency.Mapper",
      "concurrency.Combiner",
      "concurrency.Maps",
      "concurrency.Combinations",
      "concurrency.FlowOps",
      "concurrency.FlowScopes",
      "concurrency.TaskDependencies",
      "concurrency.TaskDependencySets"]

    check project.modules[3].canonicalName == BuiltinProcessModuleName
    check project.modules[3].sourcePaths == @[BuiltinProcessSourcePath]
    check project.modules[4].canonicalName == BuiltinIoModuleName
    check project.modules[4].sourcePaths == @[
      "eido://stdlib/io/console.eido",
      "eido://stdlib/io/BufferLease.eido",
      "eido://stdlib/io/BufferReadBody.eido",
      "eido://stdlib/io/BufferResource.eido",
      "eido://stdlib/io/BufferWriteBody.eido",
      "eido://stdlib/io/BufferedReaderResult.eido",
      "eido://stdlib/io/BufferedReaderState.eido",
      "eido://stdlib/io/BufferedReaders.eido",
      "eido://stdlib/io/BufferedWriter.eido",
      "eido://stdlib/io/BufferedWriterResource.eido",
      "eido://stdlib/io/BufferedWriterResult.eido",
      "eido://stdlib/io/BufferedWriterState.eido",
      "eido://stdlib/io/BufferedWriters.eido",
      "eido://stdlib/io/ByteBuffer.eido",
      "eido://stdlib/io/ByteBufferResult.eido",
      "eido://stdlib/io/ByteBuffers.eido",
      "eido://stdlib/io/CopyResult.eido",
      "eido://stdlib/io/Flushable.eido",
      "eido://stdlib/io/IoResult.eido",
      "eido://stdlib/io/IoStatus.eido",
      "eido://stdlib/io/MemoryStreamReader.eido",
      "eido://stdlib/io/MemoryStreamWriter.eido",
      "eido://stdlib/io/MemoryStreams.eido",
      "eido://stdlib/io/NativeBuffers.eido",
      "eido://stdlib/io/OwnedByteBuffer.eido",
      "eido://stdlib/io/PositionResult.eido",
      "eido://stdlib/io/RandomReader.eido",
      "eido://stdlib/io/RandomWriter.eido",
      "eido://stdlib/io/Reader.eido",
      "eido://stdlib/io/SeekOrigin.eido",
      "eido://stdlib/io/Seekable.eido",
      "eido://stdlib/io/Streams.eido",
      "eido://stdlib/io/Writer.eido"]
    check project.modules[5].canonicalName == BuiltinStorageModuleName
    check project.modules[5].sourcePaths == @[
      BuiltinStorageSourcePath, BuiltinRawStorageAlgorithmsSourcePath, BuiltinAlignmentSourcePath, BuiltinAlignedHeapBackingSourcePath
    ]
    check project.modules[5].exports == @["Storage", "Alignment"]
    check project.modules[5].dependencies.len == 0
    check BuiltinStorageModuleName in project.modules[7].dependencies
    check project.modules[6].canonicalName == BuiltinCollectionsModuleName
    check project.modules[6].sourcePaths == @[
      BuiltinArraySourcePath,
      BuiltinStorageArraySourcePath,
      BuiltinArraysSourcePath,
      "eido://stdlib/collections/Map.eido",
      "eido://stdlib/collections/MapCursor.eido",
      "eido://stdlib/collections/Maps.eido",
      "eido://stdlib/collections/HashMaps.eido",
      "eido://stdlib/collections/HashMapState.eido",
      "eido://stdlib/collections/HashMapBacking.eido",
      "eido://stdlib/collections/HashMapCursorState.eido"
    ]
    check project.modules[6].exports == @["Array", "Arrays", "Map", "MapCursor", "Maps", "HashMaps"]
    check project.modules[7].canonicalName == BuiltinMemoryModuleName
    check project.modules[7].sourcePaths.len == 0
    check project.modules[7].children == @[
      BuiltinManagedGcModuleName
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
    check "MemoryPolicy.operations.objectAcquire" in project.modules[8].policySources[0].text
    check project.modules[9].canonicalName == BuiltinTextModuleName
    check project.modules[9].sourcePaths == @[BuiltinStringRuntimeSourcePath]
    check project.modules[9].exports.len == 0
    check project.modules[10].canonicalName == BuiltinRuntimeModuleName
    check project.modules[10].sourcePaths == @[BuiltinCopyRuntimeSourcePath]
    check project.modules[10].exports.len == 0

    check project.modules[11].canonicalName == "eido.stdlib.network"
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
      "eido://stdlib/network/tcp/TcpStreamReader.eido",
      "eido://stdlib/network/tcp/TcpStreamWriter.eido",
      "eido://stdlib/network/tcp/TcpStreams.eido",
      "eido://stdlib/network/tcp/TransferOperations.eido",
      "eido://stdlib/network/tcp/options/TcpClientOptions.eido",
      "eido://stdlib/network/tcp/options/TcpConnectionOptions.eido",
      "eido://stdlib/network/tcp/options/TcpListenOptions.eido",
      "eido://stdlib/network/tcp/results/TcpConnectionResult.eido",
      "eido://stdlib/network/tcp/results/TcpListenerResult.eido",
      "eido://stdlib/network/tcp/results/TransferResult.eido"]
    check project.modules[11].sourcePaths == networkPaths
    check project.modules[11].exports == @["NetworkStatus", "Tcp", "TcpConnection", "TcpListener", "TcpStreams"]
    check project.modules[11].allowsExternalImplementation == @["TcpConnection", "TcpListener"]
    check project.modules[2].allowsExternalImplementation.len == 0
    check BuiltinStorageModuleName in project.modules[11].dependencies
    check BuiltinStdlibModuleName in project.modules[0].dependencies
    check project.modules[12].canonicalName == "eido.stdlib.concurrency"
    check project.modules[12].exports == @["AtomicInt", "AtomicInts", "AtomicBool", "AtomicBools", "TaskStatus", "ExecutionRuntime", "TaskResults", "Task", "Actions", "TaskBody", "TaskScope", "ExecutionPolicy", "Execution", "ActionBody", "Scopes", "Tasks", "ScopeBody", "Runtimes", "Mutex", "Mutexes", "Semaphore", "Semaphores", "Event", "Events", "Latch", "Latches", "Barrier", "Barriers", "Channel", "Channels", "Mapper", "Combiner", "Maps", "Combinations", "FlowOps", "FlowScopes", "TaskDependencies", "TaskDependencySets"]
    check BuiltinStorageModuleName in project.modules[12].dependencies
    check project.modules[12].sourcePaths == @[
      "eido://stdlib/concurrency/TaskStatus.eido",
      "eido://stdlib/concurrency/api/ActionBody.eido",
      "eido://stdlib/concurrency/api/Actions.eido",
      "eido://stdlib/concurrency/api/Combinations.eido",
      "eido://stdlib/concurrency/api/Combiner.eido",
      "eido://stdlib/concurrency/api/Execution.eido",
      "eido://stdlib/concurrency/api/ExecutionPolicy.eido",
      "eido://stdlib/concurrency/api/ExecutionRuntime.eido",
      "eido://stdlib/concurrency/api/FlowOps.eido",
      "eido://stdlib/concurrency/api/FlowScopeStart.eido",
      "eido://stdlib/concurrency/api/FlowScopes.eido",
      "eido://stdlib/concurrency/api/FlowValue.eido",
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
      "eido://stdlib/concurrency/api/TaskDependencies.eido",
      "eido://stdlib/concurrency/api/TaskDependencyCursor.eido",
      "eido://stdlib/concurrency/api/TaskDependencySetState.eido",
      "eido://stdlib/concurrency/api/TaskDependencySets.eido",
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
      "eido://stdlib/concurrency/providers/NativeIoJobs.eido",
      "eido://stdlib/concurrency/providers/NativeRuntimeIdentity.eido",
      "eido://stdlib/concurrency/providers/NativeScheduler.eido",
      "eido://stdlib/concurrency/providers/NativeSync.eido",
      "eido://stdlib/concurrency/providers/NativeTaskRunner.eido",
      "eido://stdlib/concurrency/providers/NativeWorkers.eido",
      "eido://stdlib/concurrency/providers/WorkerEntry.eido",
      "eido://stdlib/concurrency/scheduler/ActionTask.eido",
      "eido://stdlib/concurrency/scheduler/CombineTask.eido",
      "eido://stdlib/concurrency/scheduler/DedicatedSlot.eido",
      "eido://stdlib/concurrency/scheduler/ExecutionLink.eido",
      "eido://stdlib/concurrency/scheduler/ExecutionRegistry.eido",
      "eido://stdlib/concurrency/scheduler/FlowCompleted.eido",
      "eido://stdlib/concurrency/scheduler/IoJob.eido",
      "eido://stdlib/concurrency/scheduler/MapTask.eido",
      "eido://stdlib/concurrency/scheduler/RejectedTask.eido",
      "eido://stdlib/concurrency/scheduler/RuntimeLink.eido",
      "eido://stdlib/concurrency/scheduler/RuntimeRegistry.eido",
      "eido://stdlib/concurrency/scheduler/RuntimeState.eido",
      "eido://stdlib/concurrency/scheduler/ScopeLink.eido",
      "eido://stdlib/concurrency/scheduler/ScopeRegistry.eido",
      "eido://stdlib/concurrency/scheduler/ScopeState.eido",
      "eido://stdlib/concurrency/scheduler/TaskCell.eido",
      "eido://stdlib/concurrency/scheduler/TaskDependency.eido",
      "eido://stdlib/concurrency/scheduler/TaskDependencyId.eido",
      "eido://stdlib/concurrency/scheduler/TaskPrerequisite.eido",
      "eido://stdlib/concurrency/scheduler/TaskPrerequisites.eido",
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
    check project.modules[18].canonicalName == "eido.stdlib.resources"
    check project.modules[18].sourcePaths == @[
      "eido://stdlib/resources/NativeResources.eido",
      "eido://stdlib/resources/OwnedResourceGroup.eido",
      "eido://stdlib/resources/Resource.eido",
      "eido://stdlib/resources/ResourceBody.eido",
      "eido://stdlib/resources/ResourceEntry.eido",
      "eido://stdlib/resources/ResourceGroup.eido",
      "eido://stdlib/resources/ResourceGroups.eido",
      "eido://stdlib/resources/ResourceRegistry.eido",
      "eido://stdlib/resources/ResourceResult.eido",
      "eido://stdlib/resources/ResourceScopeEntry.eido",
      "eido://stdlib/resources/ResourceScopes.eido",
      "eido://stdlib/resources/ResourceValues.eido",
      "eido://stdlib/resources/Resources.eido"]
    check project.modules[19].canonicalName == "eido.stdlib.filesystem"
    check project.modules[19].sourcePaths == @[
      "eido://stdlib/filesystem/CopyFileBody.eido",
      "eido://stdlib/filesystem/Directories.eido",
      "eido://stdlib/filesystem/DirectoryEntry.eido",
      "eido://stdlib/filesystem/DirectoryHandle.eido",
      "eido://stdlib/filesystem/DirectoryOpenResult.eido",
      "eido://stdlib/filesystem/DirectoryResource.eido",
      "eido://stdlib/filesystem/FileHandle.eido",
      "eido://stdlib/filesystem/FileMetadata.eido",
      "eido://stdlib/filesystem/FileOpenResult.eido",
      "eido://stdlib/filesystem/FileOptions.eido",
      "eido://stdlib/filesystem/FileResource.eido",
      "eido://stdlib/filesystem/Files.eido",
      "eido://stdlib/filesystem/NativeFiles.eido",
      "eido://stdlib/filesystem/OsDirectory.eido",
      "eido://stdlib/filesystem/OsFile.eido",
      "eido://stdlib/filesystem/PathResult.eido",
      "eido://stdlib/filesystem/Paths.eido",
      "eido://stdlib/filesystem/ReadTextBody.eido",
      "eido://stdlib/filesystem/TemporaryFileResult.eido",
      "eido://stdlib/filesystem/TemporaryFiles.eido",
      "eido://stdlib/filesystem/TextDecoder.eido",
      "eido://stdlib/filesystem/TextResult.eido",
      "eido://stdlib/filesystem/WriteBytesBody.eido",
      "eido://stdlib/filesystem/WriteTextBody.eido"]
    check project.sources.len == 225
    check project.sources[0].moduleName == "shop"
    check project.sources[1].moduleName == "shop.payments"
    var sourceIndex = 2
    for moduleIndex in [3, 4, 5, 6, 8, 9, 10, 11, 12, 18, 19, 20]:
      let module = project.modules[moduleIndex]
      for path in module.sourcePaths:
        let source = project.sources[sourceIndex]
        check source.path == path
        check source.moduleName == module.canonicalName
        case moduleIndex
        of 8:
          check source.origin == soMemoryPolicyRuntime
          check source.runtimeCapability == lrcNone
        of 9:
          check source.origin == soLanguageRuntime
          check source.runtimeCapability == lrcString
        of 10:
          check source.origin == soLanguageRuntime
          check source.runtimeCapability == lrcClassCopy
        else:
          check source.origin == soOrdinary
          check source.runtimeCapability == lrcNone
        inc sourceIndex
    check sourceIndex == project.sources.len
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
    writeFile(root / "a/nested/First.eido", "class First { behavior operations { Int value; } }")
    writeFile(root / "b/Second.eido", "class Second { behavior operations { Int value; } }")
    writeFile(root / "policy.eido", "function main() {}")
    writeFile(root / "b/ignore.txt", "not source")
    writeFile(root / "child/module.yaml", "module: child\nsources: [.]\n")
    writeFile(root / "child/Child.eido", "class Child { behavior operations { Int value; } }")
    writeFile(root / "other/module.yaml", "module: other\nsources: [.]\n")
    writeFile(root / "other/Unregistered.eido", "class Unregistered { behavior operations { Int value; } }")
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
    writeFile(root / "logic/Helper.eido", "class Helper { behavior operations { Int value; } }")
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
    writeFile(root / "Package.eido", "class Package { behavior operations { Int value; } }")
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
