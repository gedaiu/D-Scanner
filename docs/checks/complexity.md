# Complexity and control flow

Functions that branch, nest or chain more than a reader can follow.

This file is generated with `dscanner --configReference README.md`. Every example in it is run by the unit tests. [Back to the configuration reference](../../README.md#configuration-reference).

[`cyclomatic_complexity`](#cyclomatic_complexity) · [`early_return`](#early_return) · [`else_if_chain`](#else_if_chain) · [`enforce`](#enforce) · [`max_boolean_operators`](#max_boolean_operators) · [`member_chain`](#member_chain) · [`nested_if`](#nested_if) · [`nested_loop`](#nested_loop) · [`param_mutation`](#param_mutation) · [`polymorphism`](#polymorphism)

## `cyclomatic_complexity`

Enable cyclomatic complexity check.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `max` | int | `50` | Maximum cyclomatic complexity after which to issue warnings. |

The example uses this configuration:

```yaml
checks:
  cyclomatic_complexity:
    enabled: true
    max: 3
```

Reported:

```d
bool isOutside(int value)
// warning: Cyclomatic complexity of this function is 4.
{
	if (value < 0) return true;
	return value > 100;
}
```

Accepted:

```d
bool isOutside(int value)
{
	return value < 0 || value > 100;
}
```

## `early_return`

Check for functions whose whole body is a single if statement.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void countReady(bool ready, ref int count)
{
	if (ready)
	// warning: Function body is a single if; invert the condition and return early.
	{
		count++;
	}
}
```

Accepted:

```d
void countReady(bool ready, ref int count)
{
	if (!ready) return;

	count++;
}
```

## `else_if_chain`

Check for if/else if chains whose every branch assigns the same target or returns.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `max` | int | `1` | Maximum number of else if branches in a chain that only picks a value. |

Reported:

```d
int fee(int weight)
{
	int price;
	if (weight < 1) price = 2;
	// warning: If chain with 4 branches only picks a value; extract a function with early returns.
	else if (weight < 5) price = 4;
	else if (weight < 10) price = 6;
	else price = 8;
	return price;
}
```

Accepted:

```d
int fee(int weight)
{
	if (weight < 1) return 2;
	if (weight < 5) return 4;
	if (weight < 10) return 6;
	return 8;
}
```

## `enforce`

Check for if statements that only throw, which could use enforce.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void validate(int count)
{
	if (count < 0) throw new Exception("Negative count");
	// warning: if-throw can be replaced with enforce.
}
```

Accepted:

```d
import std.exception : enforce;

void validate(int count)
{
	enforce(count >= 0, "Negative count");
}
```

## `max_boolean_operators`

Check for conditions with too many && and || operators.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `max` | int | `2` | Maximum number of && and \|\| operators in a condition. |

Reported:

```d
bool canShip(bool paid, bool packed, bool open, bool staffed)
{
	if (paid && packed && open && staffed) return true;
	// warning: Condition has 3 boolean operators; the maximum is 2.
	return false;
}
```

Accepted:

```d
bool canShip(bool paid, bool packed, bool open, bool staffed)
{
	const ready = paid && packed;
	return ready && open && staffed;
}
```

## `member_chain`

Check for long member access chains (Law of Demeter)

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `max` | int | `2` | Maximum number of dots in a member access chain. |
| `value_steps` | list | `[]` | Member names that act on the value, such as exec, array or front, and are not counted as links. |

Reported:

```d
struct Address { string region; }
struct Customer { Address address; }
struct Order { Customer customer; }

string region(Order order)
{
	return order.customer.address.region;
	// warning: Member chain has 3 links; the maximum is 2.
}
```

Accepted:

```d
struct Address { string region; }
struct Customer { Address address; }
struct Order { Customer customer; }

string region(Order order)
{
	const address = order.customer.address;
	return address.region;
}
```

## `nested_if`

Check for if statements nested inside other if statements.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void countActive(bool ready, bool active, ref int count)
{
	if (ready)
	{
		if (active) count++;
		// warning: Nested if statement; use early returns or combine conditions.
	}
}
```

Accepted:

```d
void countActive(bool ready, bool active, ref int count)
{
	if (ready && active) count++;
}
```

## `nested_loop`

Check for loops nested inside other loops.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int total(int[][] batches)
{
	int sum;
	foreach (batch; batches)
		foreach (score; batch)
		// warning: Nested loop; extract the inner loop into a function or use range algorithms.
			sum += score;
	return sum;
}
```

Accepted:

```d
import std.algorithm : sum;

int total(int[][] batches)
{
	int result;
	foreach (batch; batches)
		result += batch.sum;
	return result;
}
```

## `param_mutation`

Check for assignments to function parameters.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int nextEven(int value)
{
	value += 2;
	// warning: Parameter `value` is reassigned; use a local variable instead.
	return value & ~1;
}
```

Accepted:

```d
int nextEven(int value)
{
	const next = value + 2;
	return next & ~1;
}
```

## `polymorphism`

Check for switch statements and if chains that dispatch on a tag field such as kind.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `min_branches` | int | `3` | Minimum number of branches on a tag field before polymorphism warns. |
| `ignored_enums` | list | `[]` | Enums whose dispatch polymorphism ignores, such as library tags like Json.Type. |

Reported:

```d
enum Kind { letter, parcel, crate }
struct Shipment { Kind kind; }

int fee(Shipment shipment)
{
	final switch (shipment.kind)
	// warning: Dispatch on `kind`; consider polymorphism instead.
	{
	case Kind.letter: return 1;
	case Kind.parcel: return 5;
	case Kind.crate: return 20;
	}
}
```

Accepted:

```d
interface Shipment { int fee(); }

class Letter : Shipment { int fee() { return 1; } }
class Parcel : Shipment { int fee() { return 5; } }
class Crate : Shipment { int fee() { return 20; } }
```
