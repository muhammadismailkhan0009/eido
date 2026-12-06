# Collections

Status: fixed-size Array and the first flat Map/HashMap implementation.

Eido collections are ordinary SDK Eido code built above `Storage<T>`. The compiler does not own Array or Map algorithms.

## Public architecture

The first collection is a fixed-size generic array exposed through an interface:

```eido
interface Array<T> {
    function size() returns Int;
    function get(Int index) returns T;
    function setAt(Int index, T value);
    function release();
}
```

Construction is grouped under the exported static generic factory:

```eido
var values = Arrays<Int>.operations.create(3);
values.setAt(0, 40);
values.setAt(1, 2);
var result = values.get(0) + values.get(1);
values.release();
```

The concrete `StorageArray<T>` implementation is module-internal and cannot be named by application modules. Its backing state is:

```text
StorageArray<T>
    ↓
Storage<T>
    ↓
raw Storage<Byte>
```

This preserves the module rule that explicit export roots are interfaces or static-only classes. Collection implementation state does not become a public architectural root.

## Current behavior

- fixed capacity chosen at creation;
- zero-based indexed `get` / `setAt`;
- `size()` reports capacity;
- bounds/liveness checks are inherited from `Storage<T>`;
- `release()` explicitly releases the owned Storage backing;
- ordinary classic `for` loops are sufficient for traversal in the current language.

The underlying `Storage<T>` now supports primitive values, `String`, and inline class payloads. However, the initial generic `Array<T>` implementation has not yet been validated for class-valued `setAt`/`get` against Eido's explicit `ref`/`copy` and detached-return rules. Do not treat `Array<Class>` as supported until those collection API semantics are resolved and covered by native tests. This is a collections-layer limitation, not a missing raw allocator.

## Deferred

The first slice intentionally does not add:

- general iterator/generator protocols beyond MapCursor;
- `for-each` syntax;
- dynamic List growth;
- Set and alternative Map implementations;
- automatic collection resource finalization;
- generic interface inheritance.

Those should be driven by actual collection/application requirements.

## Map and HashMap (2026-12-03)

The four primary collection interfaces remain independent; no common
Collection parent is required. Map and MapCursor are exported, externally
implementable contracts; HashMapState, backing and cursor state are internal.

```eido
import eido.stdlib.collections.Maps;

function main() returns Int {
    var map = Maps<String,Int>.operations.create();
    map.put("Paderborn", 42);
    var result = map.get("Paderborn");
    map.release();
    if result exists { return result; }
    return -1;
}
```

The explicit import currently disambiguates the collections Maps factory from
the preexisting concurrency.Maps task combinator. Both APIs remain intact.
HashMaps<K,V> is unambiguous. Maps delegates to HashMaps by default.

```eido
interface Map<K,V> {
    function size() returns Int;
    function isEmpty() returns Bool;
    function get(K key) returns V?;
    function contains(K key) returns Bool;
    function put(K key, V value) returns Bool;
    function remove(K key) returns Bool;
    function merge(K key, V value, function(V,V) returns V combine) returns V;
    function entries() returns MapCursor<K,V>;
    function clear();
    function release();
}

interface MapCursor<K,V> {
    function next() returns Bool;
    function key() returns K;
    function value() returns V;
}
```

Factories: Maps/HashMaps.create(), Maps/HashMaps.withCapacity(expectedEntries),
HashMaps.withPolicy(expectedEntries, hashFunction, equalityFunction). All
return Map<K,V>. Capacity is a construction hint (minimum entry room), not
a universal operation. put returns true on insertion, false on replacement.
remove returns true on a successful deletion. merge inserts when absent,
otherwise calls combine(old,new) once. A missing remove is not a mutation;
put/merge including replacement, successful remove, clear and release
invalidate existing cursors. next returns false at exhaustion; key/value
require a successful next. No stable iteration order. clear retains storage;
release is terminal and explicit (no automatic finalizer). Map owns backing,
cursor keeps the map owner reachable but cannot extend explicit backing life.
All operations require external synchronization if shared.

### Storage and hashing

All probing, insertion, deletion, resizing, merge and traversal are ordinary
Eido. The scalar SwissTable-inspired implementation uses contiguous separate
control bytes (0 empty, 1 tombstone, remaining tags encode seven-bit
fingerprints), full cached 64-bit hashes, keys and values. Power-of-two
capacity, linear probing with bounded search, 7/8 used-slot threshold, same-size
tombstone cleanup or doubling; the owner object is replaced after copying live
entries. Cached hashes let rehashing avoid invoking user callbacks and
pre-filter full-key comparisons. Rehashing does not allocate per-entry GC
objects. No SIMD/grouped control scanning yet. Backing width/stride overflow
checks run before allocation; allocation failures are not recoverable
transactionally under the current language error model.

Hash<T>.operations.hash and Equality<T>.operations.equal are reusable value operations (numeric SDK);
FlatValues<T>.operations.validate establishes the supported storage subset. General
compiler/backend bridge selects default semantics by concrete type, not a
map-specific compiler rule. Deterministic integer hash avalanche; String hash
over UTF-8 bytes (FNV-1a then avalanche, no temporary native String conversion);
content equality. Default floating keys normalize signed zero and all NaNs
to equivalent keys, so equality and hashing agree. Numerical/Boolean custom
scalars without custom equality support default keys. Opaque/composite values
or custom equality bindings require explicit callbacks. Default construction
of such a key type currently traps before allocation rather than producing a
compile-time diagnostic, because both factory paths are specialized together.
Values may be primitives, String or identity-free representations, including
composites. Optional elements, ordinary managed-class/interface references
and owning Storage descriptors are rejected by flat-value specialization
(current GC does not trace raw backing). No cryptographic or keyed hash-flood
resistance; callbacks must be deterministic and consistent with equality.
Custom hash/equality/merge callbacks must not mutate the map: a version check
after callbacks traps on mutation or release before stale slots are used.
Mutations performed by a callback are not rolled back; no thread safety.

### Verification

Run the native integration:
```sh
nim r --hints:off --path:compiler/src --path:tools/cli/src tests/integration/maps_test.nim
```

The suite is registered in the integration test runner. Existing Array
behavior is unchanged. List, Set, managed-reference backing, generic cursor
algorithms, SIMD probing and 1BRC migration/performance remain future work.
