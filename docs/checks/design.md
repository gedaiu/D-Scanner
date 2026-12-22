# Design and structure

How modules, types and parameters are divided.

This file is generated with `dscanner --configReference README.md`. Every example in it is run by the unit tests. [Back to the configuration reference](../../README.md#configuration-reference).

[`cross_layer_import`](#cross_layer_import) · [`duplicate_code`](#duplicate_code) · [`explicit_return_type`](#explicit_return_type) · [`feature_envy`](#feature_envy) · [`flag_params`](#flag_params) · [`forbidden_imports`](#forbidden_imports) · [`forwarding_class`](#forwarding_class) · [`hidden_concept`](#hidden_concept) · [`hybrid_class`](#hybrid_class) · [`parameter_clump`](#parameter_clump) · [`public_import_only_module`](#public_import_only_module)

## `cross_layer_import`

Check that imports follow the module layering declared in layers.json.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `layers_file` | string | `''` | Path to the layers.json for cross_layer_import; empty searches upward from each file. |

The example is the file `source/shop/web/routes.d`.

The project also holds `layers.json`:

```json
{
	"layers": {
		"shop": {
			"shop.core": [],
			"shop.jobs": ["shop.core"],
			"shop.web": ["shop.core"]
		}
	}
}
```

Reported:

```d
module shop.web.routes;

import shop.core.order;
import shop.jobs.invoice;
// warning: `shop.web` may not import `shop.jobs.invoice`. Its layers.json entry allows: shop.core.
```

Accepted:

```d
module shop.web.routes;

import shop.core.order;
```

## `duplicate_code`

Check for structurally duplicated code, even when names differ.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `min_nodes` | int | `25` | Smallest subtree or statement window, in AST nodes, that duplicate_code reports. |
| `ignore_literals` | bool | `false` | Treat copies that differ only in literal values as duplicates. |

Reported:

```d
int partsTotal(int[] parts, int credit) {
	int total;
	foreach (price; parts)
		total += price > 0 ? price + price / 10 : 0;
	return total > credit ? total - credit : 0;
}
// warning: Code duplicated at duplicate_code_example.d(9:41); extract a shared function.

int laborTotal(int[] rates, int credit) {
	int total;
	foreach (price; rates)
		total += price > 0 ? price + price / 10 : 0;
	return total > credit ? total - credit : 0;
}
// warning: Code duplicated at duplicate_code_example.d(1:41); extract a shared function.
```

Accepted:

```d
int totalAfterCredit(int[] charges, int credit) {
	int total;
	foreach (price; charges)
		total += price > 0 ? price + price / 10 : 0;
	return total > credit ? total - credit : 0;
}

int partsTotal(int[] parts, int credit) { return totalAfterCredit(parts, credit); }
int laborTotal(int[] rates, int credit) { return totalAfterCredit(rates, credit); }
```

## `explicit_return_type`

Check for auto return types on functions whose return type can be named.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
auto capacity() { return 64; }
// warning: Function `capacity` infers its return type; name the type instead of `auto`.
```

Accepted:

```d
int capacity() { return 64; }
```

## `feature_envy`

Check for methods that use another object's members more than their own.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `min_accesses` | int | `5` | Smallest number of uses of one other object that feature_envy reports. |
| `ratio` | int | `2` | How many times more a method must use the other object than its own members before feature_envy reports it. |
| `ignored_types` | list | `[]` | Types feature_envy ignores, such as library types the code cannot extend. |

Reported:

```d
struct Order { int price, quantity, shipping, tax, fee; }

struct Invoice
{
	int discount;

	int total(Order order)
	// warning: `total` uses `order` 5 times and its own members 1 times; move it to `order`'s type.
	{
		return order.price * order.quantity + order.shipping + order.tax + order.fee - discount;
	}
}
```

Accepted:

```d
struct Order
{
	int price, quantity, shipping, tax, fee;

	int subtotal() { return price * quantity + shipping + tax + fee; }
}

struct Invoice
{
	int discount;

	int total(Order order) { return order.subtotal() - discount; }
}
```

## `flag_params`

Check for bool parameters and bare true or false arguments.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `ignored_calls` | list | `[]` | Function names whose bool parameters and arguments are values, not flags, for flag_params. |

Reported:

```d
void save(string path, bool overwrite);
// warning: Parameter `overwrite` is a bool flag; split the function or use a named enum.

void saveReport()
{
	save("report.csv", true);
	// warning: Bare `true` argument; use a named enum or a named argument.
}
```

Accepted:

```d
enum WriteMode { create, overwrite }

void save(string path, WriteMode mode);

void saveReport()
{
	save("report.csv", WriteMode.overwrite);
}
```

## `forbidden_imports`

Check for imports of modules listed in forbidden_imports.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `imports` | list | `[]` | Modules or packages that must not be imported. |

The example uses this configuration:

```yaml
checks:
  forbidden_imports:
    enabled: true
    imports: [std.stdio]
```

Reported:

```d
import std.stdio : writefln;
// warning: Import of `std.stdio` is forbidden.

void report(int total) { writefln("Total: %s", total); }
```

Accepted:

```d
import std.experimental.logger : infof;

void report(int total) { infof("Total: %s", total); }
```

## `forwarding_class`

Check for classes that only forward every call to a single field.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
class Queue { int first(); int last(); }

class QueueView
// warning: Class `QueueView` only forwards calls to `queue`; use the field directly or alias this.
{
	Queue queue;

	int first() { return queue.first(); }
	int last() { return queue.last(); }
}
```

Accepted:

```d
class Queue { int first(); int last(); }

class QueueView
{
	Queue queue;

	alias queue this;
}
```

## `hidden_concept`

Check for private members, accessors, field clumps and private helpers that hint at a hidden concept.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
class Counter
{
	private int count;
	// warning: Field `count` is private; make it public, or move it with the code that uses it into its own type.
}
```

Accepted:

```d
class Counter
{
	int count;
}
```

## `hybrid_class`

Check for classes that mix public mutable fields with methods.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
class Counter
// warning: Class `Counter` mixes public fields and methods; make the fields private or turn it into a plain struct.
{
	int count;

	void increment() { count++; }
}
```

Accepted:

```d
class Counter
{
	private int count;

	void increment() { count++; }
}
```

## `parameter_clump`

Check for parameter groups shared by several functions and for runs of same-typed primitive parameters.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `min_size` | int | `3` | Smallest group of parameters, in any order, that parameter_clump reports when two functions share it. |
| `min_same_primitive` | int | `3` | Smallest number of same-typed primitive parameters that parameter_clump reports. |

Reported:

```d
void move(int row, int column, int depth);
// warning: `move` takes 3 `int` parameters; group the ones that belong together into a value type.
```

Accepted:

```d
struct Position { int row, column, depth; }

void move(Position destination);
```

## `public_import_only_module`

Check for modules that only contain public imports, outside package.d.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
module ledger;
// warning: Module `ledger` only re-exports other modules; rename it to package.d or add declarations.

public import std.datetime : Date;
```

Accepted:

```d
module ledger;

public import std.datetime : Date;

struct Entry { Date posted; int amount; }
```
