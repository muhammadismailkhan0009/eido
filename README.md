# Eido

**Eido** is an experimental compiled programming language for predictable, explicit, enterprise-oriented software.

The project explores a language where architectural boundaries, object semantics, contracts, module visibility, and compiler-grounded tooling are language/toolchain concerns rather than conventions layered on top of libraries.

> **Status:** pre-alpha (`0.0.1`). Eido is ready for experimentation and language development, not production use. The v0 core syntax/semantic surface is frozen for application dogfooding; further language changes should be driven by requirements that real Eido programs cannot express cleanly.

## Why Eido?

Eido is being designed around a few deliberate goals:

- **Explicit, low-surprise semantics** inspired by disciplined enterprise languages.
- **Native compilation** with a small runtime footprint; the current backend lowers to Nim and then a native executable.
- **Design by Contract in the language** through `require`, `ensure`, and class `invariant`.
- **Architectural modules and interfaces** with compiler-enforced visibility and behavioral boundaries.
- **LLM- and tooling-friendly semantics**: the compiler owns parsing, name resolution, types, contracts, symbols, and diagnostics; editor/agent tooling consumes those facts rather than reimplementing them.
- **Strong defaults without lock-in**: the `eido` CLI is the official project workflow, while compiler/project APIs remain separable so richer Maven/Gradle/Bazel-style tooling can exist later.

## Install from source

Eido currently ships as a source-installable toolchain. Binary releases/installers are planned later.

### Requirements

- Nim **2.2+** with Nimble.
- A native C toolchain usable by Nim (for example GCC or Clang).
- Git.

### Install

```bash
git clone https://github.com/muhammadismailkhan0009/eido.git
cd eido
nimble install -y
```

Verify the installation:

```bash
eido --version
eido --help
```

If `eido` is not found, make sure Nimble's binary directory is on `PATH`:

```bash
export PATH="$HOME/.nimble/bin:$PATH"
```

The installed compiler embeds the foundational Eido standard library declarations and the Nim backend's native-support source. Normal projects therefore do **not** need paths back into the cloned Eido repository.

## Quick start

Create a project anywhere on disk:

```text
hello-eido/
├── module.yaml
└── Main.eido
```

`module.yaml`:

```yaml
module: hello
sources:
  - Main.eido
children: []
dependencies: []
exports: []
provides: {}
adopts: []
```

`Main.eido`:

```eido
function main() {
    Console.writeLine("Hello, " + Process.argument(0));
}
```

Run it:

```bash
cd hello-eido
eido check
eido run -- Eido
```

Output:

```text
Hello, Eido
```

Build without running:

```bash
eido build
```

The default artifacts are kept under the project root:

```text
build/
├── bin/hello
└── generated/nim/hello_generated.nim
```

Clean generated artifacts with:

```bash
eido clean
```

`eido` discovers the owning outermost `module.yaml`, so these project commands can also be invoked from a nested child-module directory.

## CLI

```text
eido check [module.yaml]
eido build [module.yaml] [--memory=gc|none|<policy-module>] [-o <output>]
eido run [module.yaml] [--memory=gc|none|<policy-module>] [-- <application args...>]
eido test [project-directory|module.yaml] [--memory=gc|none|<policy-module>]
eido clean [module.yaml]
eido compile <source.eido>... [--memory=gc|none|<policy-module>] -o <output>
eido --help
eido --version
```

`check`, `build`, `run`, `test`, and `clean` are the normal project workflow. `eido test` resolves a project/package root and executes its conventional `tests/module.yaml` test module; an explicit project directory or production `module.yaml` may be supplied for CI or external orchestration. `--memory=gc` is the default CLI alias for the SDK policy module `eido.stdlib.memory.managed`; `--memory=none` selects no automatic policy, and `--memory=<module>` selects any loaded module that declares `policySources`. The compiler does **not** plan GC or allocate target object addresses: it produces policy-neutral layout/identity facts and generic lifecycle events. The selected Eido policy binds those events to its ordinary Eido runtime methods, and its `objectAcquire(size, alignment, typeId)` handler obtains actual storage—normally through `Storage`. The standard GC uses exactly the same policy-module path as a user policy. GC is currently the only bundled automatic policy.

`compile` is the lower-level standalone source path. Normal application development should currently prefer a `module.yaml` project because project compilation also provides the implicit SDK standard library and module architecture.

## Language features implemented today

### Core language

- Primitive types: `Bool`, `Byte`, `Short`, `Int`, `Float`, and `Char`; immutable `String` is a separate built-in value type.
- Typed functions with zero or one result.
- Local variables and explicit `set` mutation.
- Arithmetic, comparison, Boolean operators, grouping, and unary negation.
- `if` / `else if` / `else`.
- `while` and C-style `for` loops.
- `break`, `continue`, and `return`.
- Optional values with explicit presence handling.

### Unified I/O

Shared byte-stream contracts, fixed leased byte buffers, scoped resource groups,
filesystem paths/files/directories and borrowed TCP adapters work with the
existing scheduler. See [unified I/O](docs/features/unified-io.md) for API
examples, ownership rules and platform limits.

### Structured concurrency

Explicit `flow(runtime) { ... }` regions let ordinary typed calls run concurrently:
`var a = io fetchUser(id);` and `var b = cpu process(a);` establish a
dependency without a source-level join. Nested `flow { ... }` inherits the active
runtime. Regions drain their children on exit; ordinary calls stay sequential,
and shared mutable state still needs synchronization. See
[concurrency semantics and limits](docs/features/concurrency.md#structured-flow-regions--implemented-2026-11-29).

### Optional library-defined syntax

Eido has an experimental, explicitly activated compile-time extension SDK:
operators, grammar productions, structured syntax recipes, restricted typed
reflection and expansion, declaration/type generation and expression quotation.
Bundled types, lambda, pipeline and concurrency syntax providers are opt-in.
Generated core code undergoes ordinary validation; compile-time native workers
require explicit trust and are not sandboxed. See
[`docs/features/metaprogramming.md`](docs/features/metaprogramming.md) and
[`stdlib/syntax/README.md`](stdlib/syntax/README.md) for supported boundaries.

### Classes and object semantics

- Nominal classes with mandatory [behavior compartments](docs/features/behaviors.md), explicit `uses` dependencies and behavior-qualified concrete members.
- Named-field construction.
- Explicit `self` receiver semantics.
- Static/type-associated methods inferred when `self` is not required; no `static` keyword.
- Class-owned mutable state through qualified declarations such as `Int Counter.count = 0`; the process-lifetime slot itself is inline backend representation and performs no dynamic allocation. If the value refers to dynamic backing (Storage, String, class/interface identity), that backing remains owned by the corresponding Eido runtime/policy. Identity-bearing class/interface slots report their value through the same generic lifecycle boundary used by ordinary bindings.
- Generic classes and generic interfaces with compiler specialization; generic implementations such as `class Box<T> implements Value<T>` specialize to ordinary concrete runtime contracts.
- Unified `Storage<T>` memory substrate with an Eido-defined typed layer: the compiler/backend provides raw `Storage<Byte>` plus target representation facts and private typed load/store bridges, while `stdlib/storage/storage.eido` implements public typed allocation, views, slicing, capacity/address access, read/write, and release orchestration over that raw capability. `Storage<Byte>.allocateRaw` remains the single physical owned-allocation path and `size`/`alignment` expose target layout through Storage itself. Target memory-management policy and mutable bookkeeping live above this substrate in Eido. `Storage<Class>` stores inline class payloads at their existing layout/stride, not pointers to separately allocated class objects; explicit `copy` can initialize a detached inline payload and `ref` aliases an existing object without allocating. Managed-object lifetimes remain policy-owned, not Storage callbacks.
- Built-in immutable `String` now follows the same ownership boundary: target values are opaque machine-word handles, while UTF-8 bytes are allocated and reclaimed by hidden Eido language-runtime code over `Storage<Byte>`. Literals, concatenation, and equality do not use Nim-managed String backing; native/platform text is copied across the ABI boundary. Pure String computation is covered under Nim `--mm:none`.
- Explicit class graph `copy` / `ref` semantics and detached class-valued returns. Generated copy traversal preserves sharing/cycles while hidden Eido `CopyRuntime` owns the source→target memo in a growable raw Storage block and releases that scratch backing after each successful copy.
- No class inheritance.

### Interfaces

- Nominal interfaces and explicit `implements`.
- Single-interface `extends` in v0.
- Runtime interface dispatch and class-to-interface conversion.
- Generic interface applications such as `Array<Int>` and `Value<String>`; generic interface inheritance remains deferred.
- Multiple implemented interfaces when their required method identities are non-conflicting.
- Behavioral interface contracts that propagate into implementations.
- Child-interface method redeclarations may add contracts while preserving the inherited signature and parent obligations.

### Design by Contract

Eido supports contracts as compiler-owned semantic data rather than annotations or library calls:

```eido
class Account {
    Int balance;

    invariant {
        self.balance >= 0;
    }

    function debit(Int amount) returns Int {
        require {
            amount > 0;
            amount <= self.balance;
        }

        set self.balance = self.balance - amount;
        return self.balance;

        ensure {
            result >= 0;
            result == self.balance;
        }
    }
}
```

Implemented contract semantics include:

- `require` for legal invocation state.
- `ensure` for the complete observable successful post-state, including zero-result methods.
- Contextual `result` inside value-returning `ensure` blocks.
- Continuously enforced class invariants: construction, method entry/normal exit, and immediately after `set self.behaviorName.field = ...`.
- Compiler-inferred contract safety for calls used inside contracts; no source-level `pure` keyword.
- Interface `require`/`ensure` propagation into concrete implementations with separate provenance from implementation-declared contracts.

General proof optimization and full static contract implication reasoning are intentionally not implemented yet.

### Modules and project architecture

Normal Eido projects use `module.yaml` as an explicit architecture layer. The current model supports:

- parent/child modules;
- explicit dependencies;
- exported API roots;
- adopted child APIs;
- parent-owned interface providers;
- transitive public API closure;
- canonical module-owned declaration identities;
- qualified names when visible declarations are ambiguous;
- closed interface implementation within the owning module family.

A source file contains either one non-function top-level declaration (class, interface, layout, or layout selection), one or more standalone functions excluding `main`, or only the entrypoint `function main`. Comments and documentation are allowed in each category. Modules may contain any number of such files.

See [`docs/features/modules.md`](docs/features/modules.md) for the detailed model.

### Native boundary and current standard library

Eido supports bodyless native functions/methods as the boundary to backend/platform code.

The initial implicit standard library currently contains:

```text
Process.argumentCount()
Process.argument(index)
Process.exit(code)
Console.writeLine(value)
Console.errorLine(value)
Storage<T>
Array<T>
Arrays<T>.operations.create(length)
Map<K,V>
Maps<K,V>.operations.create() (explicit collections.Maps import)
HashMaps<K,V>.operations.withPolicy(expectedEntries, hash, equality)
```

The public Eido source does not reference Nim symbols. Backend-specific support remains an implementation detail of the current Nim backend.

## Enterprise demo

[`examples/enterprise_demo`](examples/enterprise_demo) is the best current end-to-end example. It demonstrates:

- a multi-module application;
- exported interfaces and a static application facade;
- internal implementations;
- interface contract inheritance;
- `require`, `ensure`, `invariant`, and contextual `result`;
- runtime interface dispatch;
- deliberate contract failures.

After installing Eido:

```bash
cd examples/enterprise_demo
eido check
eido run -- approve "Acme GmbH"
eido run -- reject "Acme GmbH"
```

The example README documents the deliberate failure scenarios as well.

## Memory-management demo

[`examples/eido-memory-management`](examples/eido-memory-management) demonstrates the post-freeze memory architecture using only ordinary Eido plus the public `Storage<T>` substrate. It contains a uniquely named internal `heap_runtime` module (avoiding collisions with the implicit `eido.stdlib.memory` module) whose class-owned `HeapState` handle is process-lifetime state while the heap backing itself is Storage-owned; allocation, alignment, accounting, reset, and release policy stays in Eido.

```bash
cd examples/eido-memory-management
eido check
eido run
```

The example is intentionally a small bump heap rather than a second GC; its purpose is to make the Eido-owned runtime architecture visible and executable. The default `gc` module declares `stdlib/memory/managed/policy.eido` as `policySources`; that build-machine Eido code binds generic lifetime/boundary/construction events through the same `MemoryPolicy` API available to custom modules. `MemoryValueRegistry` stores the resulting live identity reports, `MemoryTypeRegistry` stores field/layout metadata, and only `ManagedGcRuntime` interprets those facts as roots/traversal for mark-and-sweep. Physical backing remains delegated to `ManagedHeapAllocator` over `Storage<Byte>`. Current runtime-backed identities point directly at payload storage; the GC recovers its private header through an Eido-managed Storage back-pointer.

## Editor/tooling support

The compiler already exposes protocol-neutral tooling used by the Eido language server:

- compiler diagnostics, including unsaved-buffer checking;
- semantic hover;
- semantic tokens;
- Go to Definition across project files;
- compiler-owned formatting.

Build the language server from a clone with:

```bash
nimble buildLsp
```

The development VS Code/Cursor extension is under [`tools/vscode`](tools/vscode). It is not yet published as a marketplace extension; see its README for local development/install instructions.

## What is not implemented yet

The v0 syntax/core surface is now frozen for application dogfooding. The following remain known gaps or deferred capabilities; they should be added to the language only if real Eido programs prove that the existing core cannot express them cleanly:

- static interface-contract compatibility reasoning;
- source-level contract failure diagnostics without generated Nim stack frames;
- a finalized constructor/initialization model;
- the broader collection family (dynamic lists, sets, managed-reference maps) and `for-each` iteration; fixed-size `Array<T>` and flat `Map<K,V>` are implemented;
- enums and constants;
- a larger String/collection standard library;
- finalized class/interface equality semantics;
- source-level error handling;
- richer test discovery/reporting beyond package-owned `tests/module.yaml` execution;
- package/dependency registry and binary SDK releases.

Advanced proof optimization, cross-object invariants, atomic multi-field invariant transitions, generic functions/methods, class inheritance, and a full exception model are intentionally outside the current implemented surface.

## Build Eido from source

From the repository root:

```bash
nimble build -y
nimble test -y
nimble buildLsp -y
```

Useful locations:

```text
compiler/           compiler, semantic analysis, HIR, backend, tooling APIs
stdlib/             foundational Eido APIs and backend-native support
packages/           future higher-level ordinary Eido libraries
tools/cli/          eido CLI
tools/lsp/          language server
tools/vscode/       VS Code/Cursor development extension
tests/integration/  cross-component integration tests
docs/features/      implemented feature documentation
examples/           runnable Eido programs
```

The compiler currently uses Nim as its bootstrap implementation and native backend. The project is progressively dogfooding Eido where the language surface is sufficient.

## Design and implementation notes

- The official `eido` CLI is a default project/build tool, **not** a compiler architecture dependency. Future build systems can orchestrate the compiler/project model independently.
- LSP/editor integrations do not own Eido parsing or type semantics; the compiler remains authoritative.
- Contract runtime checks are currently always enabled. Static verification may later prove checks true/false and eliminate or reject them without changing the source contract model.
- Backend-generated Nim is an implementation artifact, not part of the Eido language specification.

For detailed implemented semantics, start with [`docs/features`](docs/features) and the current v0 specification material under [`docs/specification`](docs/specification).

## Contributing

Contributions and experiments are welcome while Eido is still pre-alpha. Read [`CONTRIBUTING.md`](CONTRIBUTING.md) before changing language semantics or compiler architecture.

## License

Eido is licensed under the MIT License. See [`LICENSE`](LICENSE).
