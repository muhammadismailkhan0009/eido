# Mandatory class behaviors

A behavior is a compile-time compartment of a class. Every class field and
method belongs to exactly one named `behavior`. Interfaces, top-level functions,
class-wide invariants and representation declarations retain their own syntax.
An empty class may have no behaviors.

```eido
interface Account {
    function deposit(Int amount);
    function getBalance() returns Int;
}

class Bank implements Account {
    behavior funds {
        Int balance;

        function getBalance() returns Int {
            return self.funds.balance;
        }
    }

    behavior operations uses funds {
        function deposit(Int amount) {
            set self.funds.balance = self.funds.balance + amount;
        }
    }
}

function main() returns Int {
    var bank = Bank { funds.balance = 100; };
    bank.operations.deposit(50);
    return bank.funds.getBalance();
}
```

## Access and dependencies

Concrete member accesses always name the declaring behavior: `self.funds.balance`,
`bank.operations.deposit(50)`, or `Counter.shared.count` for class-owned state.
Construction uses `behavior.field = value;`. A class-owned field declaration
inside its behavior retains the `Int Counter.count = 0;` form.

Within a behavior, direct access to a member of another behavior of the same
class requires `uses otherBehavior`. The rule also applies when accessing the
same class through a parameter or alias. Multiple dependencies use commas.
Dependencies are not transitive: `a uses b` and `b uses c` do not allow `a` to
access `c` directly. Cycles between declared dependencies are permitted because
the declarations do not execute anything. Missing, duplicate and self
dependencies are rejected. Behavior names are unique within their class;
nested behaviors are not supported. Member names retain their existing class-wide
uniqueness rules. Existing module visibility and mutation rules still apply.

A behavior is not a value or a separately constructible type. It introduces no
subobject, runtime dispatch, activation, injection, automatic initialization or
ownership relationship. The class remains one object. Field layout, copying,
references, allocation and reclamation retain the existing semantics.

## Interfaces and compiler integration

A class implements an interface as a whole; required methods can be distributed
across behaviors. Access through an interface remains `account.deposit(50)`.
Generic specialization preserves the behavior declarations and member metadata.
Compiler-generated flow and private adapters carry explicit behavior membership.
Declaration syntax extensions use `Syntax.operations.withBehavior`,
`withBehaviorUse`, and behavior-name arguments to `withField` and `withMethod`.
Adapter result construction keys are behavior-qualified strings.

Compiler memory-policy snapshots expose `FieldInfo.operations.behaviorName(handle)`
and `CallableInfo.operations.behaviorName(handle)` as declaration metadata.
This does not change the default GC algorithm or the Storage API's ownership
semantics. Any optimization based on behavior compartments requires a separate
policy design and measurement.

## Migration

There is no compatibility mode for members declared directly in a class body.
For simple classes a single coherent behavior is sufficient. Public factories,
status/result records and focused primitive façades retain their established
qualifiers rather than acquire artificial partitions. `Storage<T>` and
`AlignedHeapBacking` use `memory`. Complex internal classes are organized around
responsibilities, with explicit direct dependencies and unchanged interface
method names. See [SDK behavior organization](sdk-behavior-organization.md)
for the P8 inventory. Old unqualified concrete member and construction syntax
is rejected.

## Inferred effects

The compiler also provides an on-demand [behavior effect analysis](behavior-effects.md)
over specialized HIR. It distinguishes direct and transitive field effects,
construction and potential identity stores. It does not infer exclusive
ownership or change GC/scheduling behavior.
