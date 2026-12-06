# SDK behavior organization (P8)

The goal is meaningful compile-time compartments, not a required number of groups. A behavior does not add a runtime object, ownership, activation or synchronization. This pass reorganizes internal responsibilities; no optimization, language syntax or concurrency algorithm is introduced. Concrete internal qualifications change; interface signatures and existing public factory/result qualifiers are preserved. Field declaration order is preserved for the 41 classes in this pass.

## Refactored inventory

| Module / class | Behaviors |
| --- | --- |
| `collections/HashMapBacking.eido` | `storage` |
| `collections/HashMapCursorState.eido` | `positioning`, `entry` |
| `collections/storage_array.eido` | `storage` |
| `concurrency/api/TaskDependencySetState.eido` | `dependencies` |
| `concurrency/atomic/StorageAtomicBool.eido` | `backingState`, `atomic` |
| `concurrency/atomic/StorageAtomicInt.eido` | `backingState`, `atomic` |
| `concurrency/communication/ChannelQueue.eido` | `queue` |
| `concurrency/communication/ChannelRecord.eido` | `identityState`, `completion`, `linkage` |
| `concurrency/communication/ChannelState.eido` | `lifecycle`, `queues`, `sending`, `receiving` |
| `concurrency/scheduler/DedicatedSlot.eido` | `execution`, `worker`, `linkage` |
| `concurrency/scheduler/ExecutionRegistry.eido` | `registry` |
| `concurrency/scheduler/IoJob.eido` | `job` |
| `concurrency/scheduler/RuntimeRegistry.eido` | `registry`, `identities`, `shutdown` |
| `concurrency/scheduler/ScopeRegistry.eido` | `registry` |
| `concurrency/scheduler/ScopeState.eido` | `identityState`, `admission`, `lifecycle`, `ancestry`, `dependencies` |
| `concurrency/scheduler/TaskCell.eido` | `submission`, `completion`, `continuation`, `prerequisite`, `waiting` |
| `concurrency/scheduler/TaskDependency.eido` | `identityState`, `completion`, `linkage` |
| `concurrency/scheduler/TaskSubmission.eido` | `admission`, `publication` |
| `concurrency/scheduler/WorkQueue.eido` | `queue` |
| `concurrency/synchronization/CountdownLatch.eido` | `state`, `waiting` |
| `concurrency/synchronization/CyclicBarrier.eido` | `round`, `waiting` |
| `concurrency/synchronization/LogicalMutex.eido` | `ownership`, `waiting` |
| `concurrency/synchronization/ManualEvent.eido` | `state`, `waiting` |
| `concurrency/synchronization/PermitSemaphore.eido` | `permits`, `waiting` |
| `concurrency/task/TaskTransitions.eido` | `states`, `wakeResults`, `record`, `transitions` |
| `filesystem/OsDirectory.eido` | `descriptorState`, `iteration` |
| `filesystem/OsFile.eido` | `descriptorState`, `adapters`, `transfer`, `cursor`, `metadata`, `durability` |
| `io/BufferedReaderState.eido` | `buffering` |
| `io/BufferedWriterState.eido` | `buffering`, `lifecycle` |
| `io/OwnedByteBuffer.eido` | `contents`, `lease`, `transfer` |
| `memory/managed/identity_index.eido` | `table`, `probing` |
| `memory/managed/managed_heap_allocator.eido` | `regionsState`, `words`, `allocation`, `reclamation`, `statistics` |
| `memory/managed/memory_runtime.eido` | `bindings`, `metadata`, `allocation`, `temporaries`, `collection`, `invariants` |
| `memory/managed/memory_type_registry.eido` | `descriptors`, `tracing` |
| `memory/managed/memory_value_registry.eido` | `chunksState`, `freeSlots`, `words`, `bindings` |
| `memory/managed/native_memory_local.eido` | `workerSlots`, `coordination`, `memory`, `invariants` |
| `network/providers/os/tcp/OsTcpListener.eido` | `transport`, `configuration`, `endpoints`, `accepting` |
| `resources/OwnedResourceGroup.eido` | `registry`, `cleanup` |
| `resources/ResourceRegistry.eido` | `stack`, `cleanup` |
| `runtime/copy_runtime.eido` | `memo` |
| `text/string_runtime.eido` | `allocations`, `headerState`, `content` |

Previously decomposed classes remain in place: `RuntimeState`, `OsTcpConnection`, `ManagedGcRuntime`, and `HashMapState`.

## What remains intentionally grouped

- Public factories, result envelopes, options, status constants and single-purpose operations retain their existing qualifiers. Their interfaces and concrete source call sites are not needlessly redesigned.
- Native provider bridges remain focused on their provider boundary; the stateful scheduler, file, buffer and GC implementations are separated. Low-level Storage remains one `memory` compartment.
- Generated adapters, compiler phase APIs and simple test fixtures may retain one compartment. Behavior names are not a proxy for algorithmic quality.

## Compiler organization

The shared declaration record resides in `compiler/src/types/behavior.nim`. AST, HIR and semantic symbols consume it without HIR importing frontend AST declarations. Existing generic, contract, access, effect and flow semantics are unchanged.

## Validation

The migration uses resolved source references, preserves field order, and updates direct static and construction sites. Regression tests should continue to check interface conformance, ownership, GC, task/cancellation behavior, I/O and network operations. See the project decision log for the observed test results.
