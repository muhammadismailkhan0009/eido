# eido.stdlib.memory.managed

The SDK's default managed-memory policy and runtime, written in Eido. It is the implementation selected by the CLI alias `--memory=gc`; it is **not** privileged compiler logic.

`module.yaml` declares two roles:

- `policySources: [policy.eido]` — build-machine policy code that binds generic compiler lifecycle events through the public `MemoryPolicy` API.
- `sources:` — target-runtime Eido code injected only when this module is the selected policy.

The runtime contains:

- `MemoryValueRegistry` — Stable 256-slot root chunks with worker-local free lists, including direct-address roots for CPS frames.
- `MemoryTypeRegistry` — Storage-backed per-type reference-only offset descriptors, derived from generic compiler field metadata at startup.
- `ManagedHeapAllocator` — Size-segregated, non-moving regions backed by `Storage<Byte>`; worker-local leases, reclaimed slots and epoch invalidation.
- `ManagedGcRuntime` — private headers, iterative mark/sweep, allocation-triggered collection requests, temporary protection, invariant depth, and shutdown.
- `NativeMemoryLocal` — private TLS slots, atomic epoch/request/counter operations, publication synchronization and byte clearing via the portable native provider.
- `MemoryRuntime` — typed handlers bound by `policy.eido` to generic compiler events.

The ordinary compilation path knows none of those implementation classes or GC concepts. The opt-in root-shortening experiment is separately limited to the known bundled policy. It exposes program/type metadata and neutral events such as binding enter/write/leave, object storage acquisition, temporary scopes, execution boundaries, invariant lifecycle, and program exit. The selected policy decides whether and how to use them.

A project may select another module with its own `policySources` and runtime sources instead. Such a module goes through the same compiler path as this standard policy and may acquire physical memory only through normal Eido capabilities such as `Storage<T>`.

Runtime-backed identity currently points directly at object payload storage. This managed implementation keeps its private header before the payload and stores a Storage-backed header back-pointer immediately before the payload. Generated class/interface access therefore performs only representation glue; allocation and lifetime remain policy-owned Eido code.

## Concurrent default collector (2026-11-28)

The policy opts into parallel bindings, collection-request polling and stable
address roots through the generic capability API. Ordinary root and allocation
operations do not acquire a global policy mutex. Shared region/root-chunk
publication still coordinates, and collection is stop-the-world at quiescent
mutator boundaries. Collection may be deferred by unsafe or native execution;
concurrent marking, parallel marking, write barriers and generational collection
are not implemented. Region organization is inspired by Go and Immix, not a
complete implementation of either. String lifetime remains separate. GC is the sole bundled automatic policy.
