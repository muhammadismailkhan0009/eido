# HashMap feasibility probe

This is a non-production prototype for the proposed collection design, using
ordinary Eido code and the compiler at milestone 1181542. It deliberately
uses constant hashes to exercise collisions, wrapping probe sequences,
deletion, growth, replacement, same-capacity tombstone cleanup, and a negative
hash. String equality is checked on separately constructed equal content.
The executable should print 0. No compiler or SDK changes are required.

    eido check tests/prototypes/hash_map/module.yaml
    eido build tests/prototypes/hash_map/module.yaml -o /tmp/eido-hash-map-probe
    /tmp/eido-hash-map-probe

This is not a public HashMap API, benchmark, or full regression suite.
Growth overflow, release-state enforcement, robust hash functions,
full iteration and merge, and managed-reference element semantics are
not implemented in the prototype. Its closed-world function references
are stateless named callbacks. The private replaceable backing owner
is used because direct mutation of an owning Storage field currently
fails semantic analysis. Keep the public implementation within existing
ownership rules rather than permit arbitrary descriptor copies.
