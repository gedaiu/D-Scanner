# Unused and redundant code

Code that can be removed without changing what the program does.

This file is generated with `dscanner --configReference README.md`. Every example in it is run by the unit tests. [Back to the configuration reference](../../README.md#configuration-reference).

[`could_be_immutable`](#could_be_immutable) · [`final_attribute`](#final_attribute) · [`redundant_attributes`](#redundant_attributes) · [`redundant_parens`](#redundant_parens) · [`redundant_storage_classes`](#redundant_storage_classes) · [`unused_imports`](#unused_imports) · [`unused_label`](#unused_label) · [`unused_parameter`](#unused_parameter) · [`unused_variable`](#unused_variable) · [`useless_initializer`](#useless_initializer)

## `could_be_immutable`

Checks for variables that could be declared immutable.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int nextBatch(int count)
{
	int doubled = count * 2;
	// warning: Variable doubled is never modified and could have been declared const or immutable.
	return doubled + 1;
}
```

Accepted:

```d
int nextBatch(int count)
{
	immutable doubled = count * 2;
	return doubled + 1;
}
```

## `final_attribute`

Check for useless usage of the final attribute.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
final int capacity() { return 64; }
// warning: Useless final attribute, global functions are never virtual
```

Accepted:

```d
int capacity() { return 64; }
```

## `redundant_attributes`

Check for redundant attributes.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
class Counter
{
private:
	private int count;
	// warning: same visibility attribute used as defined on line 3.
}
```

Accepted:

```d
class Counter
{
private:
	int count;
}
```

## `redundant_parens`

Checks for redundant parenthesis.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void start(bool isReady)
{
	if ((isReady))
	// warning: Redundant parenthesis.
	{
	}
}
```

Accepted:

```d
void start(bool isReady)
{
	if (isReady)
	{
	}
}
```

## `redundant_storage_classes`

Check for redundant storage classes on variable declarations.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
immutable shared int requestLimit = 10;
// warning: Variable declaration for `requestLimit` has redundant attributes (`immutable`, `shared`).
```

Accepted:

```d
immutable int requestLimit = 10;
```

## `unused_imports`

Check for selective or renamed imports whose names are never used.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
import std.algorithm : map, filter;
// warning: Imported symbol `map` is never used.

auto positive(int[] scores) { return scores.filter!(score => score > 0); }
```

Accepted:

```d
import std.algorithm : filter;

auto positive(int[] scores) { return scores.filter!(score => score > 0); }
```

## `unused_label`

Checks for unused labels.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void clear(ref int count)
{
retry:
// warning: Label "retry" is not used.
	count = 0;
}
```

Accepted:

```d
void clear(ref int count)
{
	count = 0;
}
```

## `unused_parameter`

Checks for unused function parameters.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int doubled(int score, int bonus) { return score * 2; }
// warning: Parameter bonus is never used.
```

Accepted:

```d
int doubled(int score) { return score * 2; }
```

## `unused_variable`

Checks for unused variables.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int doubled(int score)
{
	int bonus = 2;
	// warning: Variable bonus is never used.
	return score * 2;
}
```

Accepted:

```d
int doubled(int score)
{
	return score * 2;
}
```

## `useless_initializer`

Check for useless user defined initializers.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int count = int.init;
// warning: Variable 'count' initializer is useless because it does not differ from the default value
```

Accepted:

```d
int count;
```
