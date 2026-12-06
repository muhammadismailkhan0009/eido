# Collections design proposal (2026-12-03)

Status: historical feasibility proposal, starting milestone 1181542.
Superseded for Map by the approved and implemented API in collections.md.
The other primary collection interfaces remain proposals; prototype preserved.
Primary workload: 1BRC. Existing Array<T>/Arrays<T> remains unchanged.
No collection-specific compiler syntax, native hash table or new allocation
mechanism proposed.

## Public API proposal

Follow existing exported interface plus static factory module pattern.
Use existing typed named-function references rather than requiring users
to create a separate policy implementation class.

    interface HashMap<K,V> {
        function size() returns Int;
        function capacity() returns Int;
        function contains(K key) returns Bool;
        function get(K key) returns V?;
        function put(K key, V value) returns Bool;
        function remove(K key) returns Bool;
        function merge(K key, V value, function(V,V) returns V combine) returns V;
        function reserve(Int expectedEntries);
        function clear();
        function entries() returns MapCursor<K,V>;
        function release();
    }

    interface MapCursor<K,V> {
        function next() returns Bool;
        function key() returns K;
        function value() returns V;
    }

    HashMaps<K,V>.create(Int expectedEntries,
        function(K) returns Int hashKey, function(K,K) returns Bool equalKeys)

This is the explicit custom-key path; a convenient default-key factory for
common types should be designed using ordinary library facilities, not a
hardcoded compiler HashMap rule. Named top-level callbacks are supported
already; bound method references and capturing closures are not.
Hash and equality must be stable, deterministic and compatible (equal keys
have the same hash). Keys may not be mutated in a way that changes those
semantics during residence. Hash callbacks must have good entropy over
the full 64-bit result; the prototype intentionally tests a poor hash.

put reports true on insertion, false on replacement. remove reports true if
present. get returns none only for absence; initial value types cannot
themselves be optional. merge inserts the supplied value on absence or
combines old and supplied values on presence, with one search (rehash may
require locating the new slot). reserve expresses minimum entry capacity,
not slot count; capacity reports the current maximum live entry count
without growth. clear retains storage, release is explicit and terminal.
Define cursor invalidation on any map mutation (including value replacement)
and release; no pointer or raw slot index escapes. No stable iteration order.
No default thread safety. Worker-local maps with post-join merge suit 1BRC.

## Implementation direction

SwissTable-inspired structure, not a promise of exact Abseil performance:
- contiguous control bytes, key slots, value slots using Storage<Byte/K/V>;
- empty/deleted/full 7-bit fingerprints, full key comparison on matching tag;
- power-of-two capacities, bounded linear probing initially, reuse first
  tombstone only after verifying no existing match; keep an empty slot;
- 7/8 used-slot threshold as initial tunable, including tombstones, grow
  or same-capacity rebuild depending on live occupancy; check allocation and
  multiplication overflow, preserve ownership and cleanup on failure;
- one backing owner class contains all Storage fields. Allocate next backing,
  reinsert occupied slots, release previous owner, replace backing reference.
  No owning descriptor copies or direct field reassignment. All allocation
  above existing Storage; no per-entry GC object for value-only entries.
- scalar reference implementation first, then benchmark grouped word/SIMD
  control probing as an internal optimization. Do not promise performance
  before measurements. HashSet should share this kernel, Vector should use
  the same backing-owner resize pattern.

Reference design: https://abseil.io/about/design/swisstables
Rust implementation reference: https://rust-lang.github.io/hashbrown/
Go design reference:
https://go.googlesource.com/website/+/b1d6741291d4867eb73bc1448a70fd80b95a4fef/_content/blog/swisstable.md

## Element semantics / safety boundary

Initial flat path: existing non-optional primitives, immutable reference-free
representation values, and String (current String runtime retains allocation
until shutdown, not ordinary GC identity). Do not advertise safe arbitrary
managed-class or interface keys/values: Storage<Class> is inline payload,
not an array of managed references, and raw regions are not implicitly GC
traced. Existing class ref/copy and detached-return rules must be preserved.
Generic element restrictions need an actionable diagnostic, using existing
specialization checks where sufficient. Do not bypass these with Int-address
casts. A subsequent general reference-aware storage/collection design must
integrate with the selected memory policy and specify explicit class identity
semantics, without a HashMap-specific compiler hack. Existing Array<Class>
has the same unresolved boundary. Hashing and byte text utilities are
library requirements; no generic default hash inference assumed.

## 1BRC adoption

Station name is at most 100 UTF-8 bytes in the challenge. Do not create a
fresh String per row: current StringRuntime retains strings until shutdown.
A fixed-width StationKey value with length and canonical bytes is a first
option (808 meaningful bits); compare actual copy/zero/hash cost with
interning/borrowed byte lookup. Never use a hash alone as a collision-free
station identifier. Station statistics can be a reference-free value;
merge(key,stats,combine) avoids repeated lookup for each row.
Validate against the existing worker-local table, not a handwaved speedup.
Measure 100k/1M/10M identical inputs and high cardinality, then full 1B
only when justified. Include hit/miss, mixed churn, adversarial collision
correctness, capacity/overflow/lifecycle checks, release and repeated growth.
No changes to the existing 1BRC example in this proposal.

## Feasibility evidence

Standalone tests/prototypes/hash_map demonstrates the scalar probing and
backing-owner technique in normal Eido. Native check/build succeeded,
output 0 with 300 colliding inserts, lookup, 150 removals, replacement,
300 additional inserts, survivor/reinsert checks, negative hash,
same-capacity cleanup and String equality. It is not production-ready or
an integrated regression. Direct self Storage field replacement currently
throws a semantic invariant error; the backing owner technique avoids
changing compiler rules. Negative Byte literals in comparison/write
contexts require explicit Convert in the probe, and primitive bare-identifier
local initialization has an existing restriction. No new compiler changes,
no performance claims, no public API implementation or commit.


## Approved Map checkpoint

User approved independent Array/List/Map/Set interfaces and simple default
factories, then specifically requested Map and HashMap implementation. The
final public contract is Map (not HashMap), includes isEmpty, excludes
capacity/reserve, and uses Maps/HashMaps.create, withCapacity and
HashMaps.withPolicy. MapCursor and Map are externally implementable. See
collections.md for the implemented API, generic value operations, safety
restrictions and current limitations. List and Set not implemented here;
Array unchanged. Allocator improvements are deferred to 1BRC performance
tuning, with the goal of comparing against Java on the user's machine.
