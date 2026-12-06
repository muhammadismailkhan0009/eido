import std/[os, strutils, unittest]
import support/[compiler_test_support, project_fixture_support]
import compile_time/[model, phase_runner]
import pipeline/[options, project_compiler]

suite "Compiler-standard Eido memory metadata":
  test "keeps compile-time contracts unavailable to ordinary Eido source":
    expect ValueError:
      discard analyzeSource("""
        function main() returns Int {
          return Compiler.operations.typeCount();
        }
      """)

    expect ValueError:
      discard analyzeSource("""
        function main() returns Int {
          return StorageInfo.operations.sizeOf(0);
        }
      """)

    expect ValueError:
      discard analyzeSource("""
        function main() {
          MemoryPolicy.operations.objectAcquire("Runtime.acquire");
        }
      """)

  test "builds policy-neutral object layout and identity-field metadata":
    let source = """
      class Child { behavior operations { Int value; } }
      class Parent {
        behavior operations {
          Byte tag;
          Int number;
          Child child;
        }
      }
      function main() {}
    """

    let program = analyzeSource(source)
    let metadata = runStandardCompileTimePhases(program, DefaultMemoryPolicy)

    check metadata.types.len == 2
    var totalFields = 0
    var identityFields = 0
    var sawAlignedParent = false

    for typeMetadata in metadata.types:
      totalFields += typeMetadata.fields.len
      check typeMetadata.alignment > 0
      check typeMetadata.size >= 0

      if typeMetadata.fields.len == 3:
        sawAlignedParent = true
        check typeMetadata.fields[0].offset == 0
        check typeMetadata.fields[1].offset == 8
        check typeMetadata.fields[2].offset == 16
        check typeMetadata.size == 24
        check typeMetadata.alignment == 8

      for field in typeMetadata.fields:
        if field.containsIdentity:
          inc identityFields

    check sawAlignedParent
    check totalFields == 4
    check identityFields == 1

    var sawStableParentIdentity = false
    for typeMetadata in metadata.types:
      if typeMetadata.className != "Parent":
        continue
      sawStableParentIdentity = true
      check typeMetadata.fields.len == 3
      check typeMetadata.fields[2].fieldName == "child"
      check typeMetadata.fields[2].containsIdentity

    check sawStableParentIdentity

  test "describes identity-valued parameters locals and receivers without selecting roots":
    let source = """
      class Box {
        behavior operations {
          Int value;
          function keep(Box other) returns Int {
            var local = Box { operations.value = other.operations.value; };
            return local.operations.value + self.operations.value;
          }
        }
      }

      function consume(Box input) returns Int {
        var localBox = Box { operations.value = input.operations.value; };
        return localBox.operations.value;
      }

      function main() returns Int {
        var box = Box { operations.value = 1; };
        return consume(box);
      }
    """

    let program = analyzeSource(source)
    let metadata = runStandardCompileTimePhases(program, DefaultMemoryPolicy)

    var sawFunctionValues = false
    var sawMethodValues = false
    for callable in metadata.callables:
      if callable.kind == ctkFunction and callable.sourceName == "consume":
        sawFunctionValues = true
        check callable.identityValues.len == 2
        check callable.identityValues[0].sourceName == "input"
        check callable.identityValues[1].sourceName == "localBox"
      if callable.kind == ctkMethod and callable.sourceName == "keep":
        sawMethodValues = true
        check callable.identityValues.len == 3
        check callable.identityValues[0].sourceName == "receiver"
        check callable.identityValues[1].sourceName == "other"
        check callable.identityValues[2].sourceName == "local"

    check sawFunctionValues
    check sawMethodValues

  test "generic metadata becomes policy-neutral generated runtime facts":
    let source = """
      class Child { behavior operations { Int value; } }
      class Parent {
        behavior operations {
          Byte tag;
          Int number;
          Child child;
        }
      }
      function main() returns Int {
        var child = Child { operations.value = 7; };
        var parent = Parent {
          operations.tag = 1;
          operations.number = 2;
          operations.child = ref child;
        };
        return parent.operations.child.operations.value;
      }
    """

    let generated = compileProjectToNim(
      fixtureProject(source),
      CompilationOptions(memoryPolicy: DefaultMemoryPolicy)
    )

    check "eido_class_Parent_memory_payload_size = int64(24)" in generated
    check "eido_class_Parent_memory_alignment = int64(8)" in generated
    check "eido_class_Parent_memory_type_id" in generated
    check "_memoryTypeRegister(" in generated
    check "_memoryTypeSetField(" in generated
    check "int64(16)" in generated
    check "var eido_memory_value_" in generated
    check "_memoryValueEnter(" in generated
    check "_memoryValueLeave(" in generated
    check "_memoryExecutionBoundary()" in generated

    check "runtimeRoot" notin generated
    check "runtimeManaged" notin generated
    check "runtimeTypeSetReferenceOffset" notin generated
    check "eido_gc_" notin generated
    check "safepoint" notin generated.toLowerAscii()

  test "generic metadata runner contains no memory-management policy":
    let projectRoot = currentSourcePath().parentDir.parentDir.parentDir.parentDir
    let runner = readFile(
      projectRoot / "compiler" / "compile_time" / "phases" /
        "memory_metadata" / "runner.eido"
    )
    let builder = readFile(
      projectRoot / "compiler" / "compile_time" / "phases" /
        "memory_metadata" / "MemoryMetadataBuilder.eido"
    )
    let gcPolicy = readFile(
      projectRoot / "stdlib" / "memory" / "managed" / "policy.eido"
    )
    let bindingResolver = readFile(
      projectRoot / "compiler" / "src" / "backend" / "nim" / "emitter" /
        "runtime_bindings.nim"
    )

    check "MemoryMetadataBuilder.operations.build();" in runner
    check "fieldCount" notin runner
    check "StorageInfo" notin runner
    check "MemoryMetadata.operations.root(" notin builder
    check "MemoryMetadata.operations.trace(" notin builder
    check "safepoint(" notin builder.toLowerAscii()
    check "collect(" notin builder.toLowerAscii()

    # Concrete handler selection belongs to Eido policy, not compiler emission.
    check "memoryValueEnter" in gcPolicy
    check "memoryObjectAllocate" in gcPolicy
    check "memoryExecutionBoundary" in gcPolicy
    check "memoryValueEnter" notin bindingResolver
    check "memoryObjectAllocate" notin bindingResolver
    check "memoryExecutionBoundary" notin bindingResolver

  test "no automatic policy accepts primitive and Storage-only programs":
    let source = """
      function main() returns Int {
        var storage = Storage<Int>.memory.allocate(2);
        Storage<Int>.memory.write(storage, 0, 42);
        var value = Storage<Int>.memory.read(storage, 0);
        Storage<Int>.memory.release(storage);
        return value;
      }
    """

    let generated = compileProjectToNim(
      fixtureProject(source),
      CompilationOptions(memoryPolicy: NoMemoryPolicy)
    )

    check "when isMainModule" in generated
    check "_memory_payload_size" notin generated
    check "memoryTypeRegister" notin generated

  test "no automatic policy rejects even zero-field class construction":
    let source = """
      class Token {}
      function main() { var token = Token {}; }
    """

    expect ValueError:
      discard compileProjectToNim(
        fixtureProject(source),
        CompilationOptions(memoryPolicy: NoMemoryPolicy)
      )

  test "no automatic policy rejects identity-bearing class declarations":
    let source = """
      class Account { behavior operations { Int balance; } }
      function main() { var account = Account { operations.balance = 1; }; }
    """

    expect ValueError:
      discard compileProjectToNim(
        fixtureProject(source),
        CompilationOptions(memoryPolicy: NoMemoryPolicy)
      )

  test "compile-time metadata contracts do not leak into target code":
    let source = """
      class Account { behavior operations { Int balance; } }
      function main() { var account = Account { operations.balance = 1; }; }
    """

    let generated = compileProjectToNim(
      fixtureProject(source),
      CompilationOptions(memoryPolicy: DefaultMemoryPolicy)
    )

    check "StorageInfo" notin generated
    check "Compiler_typeCount" notin generated
    check "MemoryMetadataBuilder" notin generated
    check "EIDO_CT" notin generated

  test "removed bundled policy is rejected rather than silently falling back":
    check DefaultMemoryPolicy.moduleName == "eido.stdlib.memory.managed"
    try:
      discard compileProjectToNim(fixtureProject("function main() returns Int { return 1; }"),
        CompilationOptions(memoryPolicy: selectMemoryPolicy("eido.stdlib.memory.rc")))
      check false
    except ValueError as error:
      check "unknown memory policy module" in error.msg
