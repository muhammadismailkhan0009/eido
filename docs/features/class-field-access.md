# Class field access

Eido reads class fields with behavior-qualified postfix dot access:

```eido
point.coordinates.x
employee.details.address.details.zip
```

Field access is an expression and may participate anywhere its resulting type
is valid:

```eido
return point.coordinates.x + 2;
```

It may also read directly from a fresh construction:

```eido
return Point { coordinates.x = 10; }.coordinates.x;
```

## Resolution

The receiver expression is analyzed first.

Its semantic type must be a nominal class type. The requested field is then
resolved from that class declaration, and the field access expression receives
the field's declared semantic type.

Therefore chained access resolves one hop at a time:

```text
employee
  : Employee
      ↓ .details.address
  : Address
      ↓ .details.zip
  : Int
```

The compiler rejects:

- access on primitive values;
- fields not declared by the receiver's nominal class.

## Precedence

Field access is postfix and binds tighter than unary and binary operators.

```eido
point.coordinates.x + 1
```

means:

```text
(point.coordinates.x) + 1
```

Access chains associate left to right:

```eido
employee.details.address.details.zip
```

means:

```text
(employee.details.address).details.zip
```

## Copy/reference boundary

A field may itself have a class type, which is necessary for chaining:

```eido
employee.details.address.details.zip
```

Eido does not silently choose whether another persistent binding should share
or detach class identity.

Therefore this remains invalid:

```eido
var address = employee.address;
```

The intent must be explicit:

```eido
var alias = ref employee.address;
var detached = copy employee.address;
```

Bare relationship replacement remains invalid:

```eido
set otherAddress = employee.address; // invalid
```

The relationship must be explicit for an existing class object:

```eido
set otherAddress = ref employee.address;
set otherAddress = copy employee.address;
```

Fresh construction and detached callable results may still replace a
class-valued local directly.

## Mutation boundary

Postfix field access remains observational outside the owning class.

External field mutation is not legal syntax:

```eido
set point.coordinates.x = 20; // invalid
```

Inside a class method, an own field must be accessed and replaced through
`self`:

```eido
set self.x = 20;
```

Unqualified own-field reads or mutations are rejected.

Own class-valued fields may be replaced through `set self.field = ...`: fresh
or detached values flow directly, while existing objects require explicit
`ref` or `copy`. External postfix field mutation remains invalid.
