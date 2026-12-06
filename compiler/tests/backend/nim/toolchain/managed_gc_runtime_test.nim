import std/[os, osproc, strutils, unittest]
import backend/nim/toolchain/compiler as nimCompiler
import pipeline/[options, project_compiler]
import stdlib/builtin_sources
import support/project_fixture_support

## Finds one ordinary generated Eido method by its source-level suffix.
proc generatedMethodName(generated, sourceName: string): string =
  let suffix = "_" & sourceName & "("
  for line in generated.splitLines:
    let stripped = line.strip()
    if stripped.startsWith("proc eido_method_") and suffix in stripped:
      return stripped["proc ".len ..< stripped.find('(')]
  raise newException(ValueError, "missing generated method '" & sourceName & "'")

suite "Managed GC runtime":
  test "generic memory metadata and GC policy are Storage-backed Eido code":
    check "AlignedHeapBacking.memory.allocate(" in BuiltinManagedHeapAllocatorSource
    check "AlignedHeapBacking.memory.releaseAddress(" in BuiltinManagedHeapAllocatorSource
    check "Storage<Byte>.memory.allocateRaw(" in BuiltinAlignedHeapBackingSource
    check "Storage<Byte>.memory.compilerReleaseNativeAddress(" in BuiltinAlignedHeapBackingSource

    check "AlignedHeapBacking.memory.allocate(" in BuiltinMemoryValueRegistrySource
    check "NativeMemoryLocal.workerSlots.slot(" in BuiltinMemoryValueRegistrySource
    check "function enterAddress(" in BuiltinMemoryValueRegistrySource
    check "function enter(" in BuiltinMemoryValueRegistrySource
    check "function update(" in BuiltinMemoryValueRegistrySource
    check "function leave(" in BuiltinMemoryValueRegistrySource

    check "Storage<Int>.memory.allocate(" in BuiltinMemoryTypeRegistrySource
    check "function registerType(" in BuiltinMemoryTypeRegistrySource
    check "function setField(" in BuiltinMemoryTypeRegistrySource
    check "function referenceCount(" in BuiltinMemoryTypeRegistrySource
    check "function referenceOffsetAt(" in BuiltinMemoryTypeRegistrySource

    check "function memoryValueEnter(" in BuiltinMemoryRuntimeSource
    check "function memoryTypeRegister(" in BuiltinMemoryRuntimeSource
    check "function memoryObjectAllocate(" in BuiltinMemoryRuntimeSource
    check "function memoryExecutionBoundary(" in BuiltinMemoryRuntimeSource

    check "MemoryValueRegistry.chunksState.firstChunk()" in BuiltinManagedGcRuntimeSource
    check "ManagedHeapAllocator.regionsState.firstRegion()" in BuiltinManagedGcRuntimeSource
    check "MemoryTypeRegistry.tracing.referenceCount(" in BuiltinManagedGcRuntimeSource
    check "MemoryTypeRegistry.tracing.referenceOffsetAt(" in BuiltinManagedGcRuntimeSource
    check "ManagedHeapAllocator.allocation.allocate(" in BuiltinManagedGcRuntimeSource
    check "ManagedHeapAllocator.reclamation.release(" in BuiltinManagedGcRuntimeSource
    check "function mark(" in BuiltinManagedGcRuntimeSource
    check "function sweep()" in BuiltinManagedGcRuntimeSource
    check "function collect()" in BuiltinManagedGcRuntimeSource
    check "ManagedGcNative" notin BuiltinManagedGcRuntimeSource
    check "traceAddress" notin BuiltinManagedGcRuntimeSource
    check "destroyAddress" notin BuiltinManagedGcRuntimeSource

  test "class-owned identity slots report generic lifetime before initialization":
    let source = """
      class Box { behavior operations { Int value; } }
      class Registry {
        behavior operations {
          Box Registry.current = Box { operations.value = 42; };
        }
      }
      function main() returns Int { return Registry.operations.current.operations.value; }
    """

    let generated = compileProjectToNim(
      fixtureProject(source),
      CompilationOptions(memoryPolicy: DefaultMemoryPolicy)
    )

    let valueEnter = generated.find("_memoryValueEnter(int64(0))")
    let initializer = generated.find(
      "eido_class_state_Registry_current = eidoMemoryTemporaryScope("
    )
    let valueUpdate = generated.find(
      "_memoryValueUpdate(eido_class_memory_value_Registry_current"
    )
    check valueEnter >= 0
    check initializer >= 0
    check valueUpdate >= 0
    check valueEnter < initializer
    check initializer < valueUpdate
    check "var eido_class_state_Registry_current: eido_class_Box" in generated
    check "eido_class_state_Registry_current = eidoStorageAllocate" notin generated
    check "eidoStorageRead(eido_class_state_Registry_current" notin generated
    check "runtimeRoot" notin generated
    check "eidoGcPushRoot" notin generated
    check "import eido_managed_gc" notin generated
    check "EidoManagedRef" notin generated
    check " = int64" in generated

  test "generated generic boundary executes Eido mark sweep and reclaims unreachable cycles":
    let source = """
      class Node {
        behavior operations {
          Node? next;
          Int value;

          function link(Node other) {
            set self.operations.next = ref other;
          }
        }
      }

      function main() returns Int {
        var left = Node { operations.next = none; operations.value = 20; };
        var right = Node { operations.next = none; operations.value = 22; };
        left.operations.link(right);
        right.operations.link(left);
        return left.operations.value + right.operations.value;
      }
    """

    var generated = compileProjectToNim(
      fixtureProject(source),
      CompilationOptions(memoryPolicy: DefaultMemoryPolicy)
    )

    check "_memoryObjectAllocate(" in generated
    check "memoryObjectPayloadOffset" notin generated
    check "template eidoMemoryPayloadAt(T: typedesc, identity: untyped)" in generated
    check "_memoryShutdown()" in generated
    check "_memoryTypeRegister(" in generated
    check "_memoryTypeSetField(" in generated
    check "_memoryValueEnter(" in generated
    check "_memoryExecutionBoundary()" in generated

    # GC policy is present only because the selected Eido runtime implements GC.
    check "_mark(" in generated
    check "_sweep()" in generated
    check "_collect()" in generated

    check "runtimeManaged" notin generated
    check "runtimeRoot" notin generated
    check "runtimeTypeSetReferenceOffset" notin generated
    check "eido_gc_" notin generated
    check "eido_trace_" notin generated
    check "eido_destroy_" notin generated
    check "eidoGcPushRoot" notin generated
    check "_allocateRaw(int64(1)," in generated
    check "_release(eido_local_" in generated

    # The managed policy uses the SDK Eido Storage<T> layer over raw Storage<Byte>.
    check "eidoStorageAllocateRaw" in generated
    check "eidoStorageFromRaw[int64]" in generated
    check "eidoStorageRaw[int64]" in generated
    check "eidoStorageAllocate[int64]" notin generated
    check "eidoStorageView[int64]" notin generated
    check "eidoStorageViewAt[int64]" notin generated

    # The program's generated main runs memory shutdown first. The heap allocator's
    # ordinary generated allocationCount method must then report no live blocks.
    let allocationCountName = generated.generatedMethodName("allocationCount")
    generated.add "\nwhen isMainModule:\n  doAssert " & allocationCountName & "() == 0\n"

    let outputPath =
      getTempDir() / ("eido_managed_gc_runtime_" & $getCurrentProcessId())
    let generatedPath = outputPath & "_generated.nim"
    defer:
      if fileExists(outputPath):
        removeFile(outputPath)
      if fileExists(generatedPath):
        removeFile(generatedPath)

    nimCompiler.compileWithNim(
      generated,
      outputPath,
      generatedSourcePath = generatedPath
    )
    check execProcess(outputPath).strip() == "42"
