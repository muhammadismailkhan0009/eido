# First-class named function references

Status: implemented closed-world named-function reference subset; full
regression, portability and performance acceptance remain open.

## Source form

```eido
function add(Int a, Int b) returns Int {
    return a + b;
}
function apply(function(Int, Int) returns Int operation, Int a, Int b) returns Int {
    return operation(a, b);
}
function main() returns Int {
    var operation = add;
    var duplicate = operation;
    return apply(duplicate, 10, 20);
}
```

A function type has an exact structural signature:
`function(T1, T2) returns R`, or `function(T1, T2)` for void.
Zero or multiple parameters and nested callable signatures are supported.
An optional result is `function(Int) returns Int?`; an optional reference is
`(function(Int) returns Int)?`. Invocation of the latter needs an exists
proof. A reference is a copyable value, not an owning class identity.
References may be rebound, passed, returned, and stored in ordinary or
generic class fields. Local function values and function-valued instance
or class-owned fields can be invoked; ordinary declared methods retain
priority over same-named fields. Capture of a named function resolves through
ordinary module/directory authorization. A callable local shadows the
same-named top-level function. The current name lookup treats a local
binding as the invocation target even if it is not callable.

## Implementation

The frontend carries recursive structural type references through
qualification and specialization; HIR function-reference expressions
identify a checked FunctionId. The initial Nim representation is an
allocation-free int64 selector, not a native code pointer. Indirect calls
are lowered to one compiler-private dispatcher per concrete signature.
Each dispatcher contains a balanced decision tree of ordinary HIR branches and direct calls to the
address-taken targets of that signature, making reachability, contract
effect inference and suspension/CPS lowering conservative and complete
within the program's closed world. A checked invocation evaluates its
selector and arguments once. An empty target set is legal; the generated
unreachable/invalid-selector path traps rather than selecting an arbitrary
target. Selector zero is reserved as invalid; valid selectors encode FunctionId + 1. The trap is compiler-internal, not source syntax.

The ABI does not expose integer conversion or native function references.
Raw Storage<function(...)> is rejected, including through generic
substitution. Normal class copy/ref and Storage provenance rules remain
applicable to callable arguments and results; this is not a new ownership
model.

## Limitations

This subset references named top-level Eido functions. Bound instance
methods, native/static-method references, general postfix invocation of
arbitrary expressions (e.g. choose(true)(1, 2)), and separately linked/open
world function-reference ABI are not implemented. A caller can bind a
returned reference to a local before invoking it. Callable fields are
supported directly. Typed macro decomposition of indirect calls remains
unsupported. No automatic closure conversion or mutable capture semantics.
Dispatch uses a balanced decision tree over address-taken candidates of the exact
signature (logarithmic worst-case comparisons); no dataflow-based target narrowing
or pointer ABI. See stabilization.md for measured results and caveats. Conservative effect inference can reject a contract even if a
particular runtime argument is pure but another compatible address-taken
target is effectful.

## Verification

tests/integration/function_references/ and function_references_test.nim
exercise local copies/rebinding, nested signatures, higher-order calls,
zero/six-argument functions, generic and static/instance field storage,
optional references, void calls, and a suspending indirect call inside a
CPU task. Native result 109 under GC and RC. Nine integration cases pass,
including arity/signature/native/optional/Storage rejection, transitive
contract-effect checks and unused higher-order declarations. The tests also
assert suspension inference for the generated dispatcher and task entry.

**Policy update (2026-11-29):** the bundled reference-counting policy has been
removed. GC is the sole bundled automatic policy. Earlier RC test and benchmark
results above are historical; custom policy support remains available.
