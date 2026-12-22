# Formatting and layout

Where braces, blank lines, attributes and declarations go.

This file is generated with `dscanner --configReference README.md`. Every example in it is run by the unit tests. [Back to the configuration reference](../../README.md#configuration-reference).

[`alias_syntax`](#alias_syntax) · [`allman_braces`](#allman_braces) · [`always_curly`](#always_curly) · [`attribute_line`](#attribute_line) · [`call_wrap`](#call_wrap) · [`callee_below_caller`](#callee_below_caller) · [`declaration_spacing`](#declaration_spacing) · [`declare_near_use`](#declare_near_use) · [`function_attribute`](#function_attribute) · [`if_constraints_indent`](#if_constraints_indent) · [`imports_sortedness`](#imports_sortedness) · [`local_import`](#local_import) · [`long_line`](#long_line) · [`number_style`](#number_style) · [`statement_spacing`](#statement_spacing)

## `alias_syntax`

Check for uses of the old-style alias syntax.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
alias ulong TicketId;
// warning: Prefer the new "'alias' identifier '=' type ';'" syntax to the old "'alias' type identifier ';'" syntax.
```

Accepted:

```d
alias TicketId = ulong;
```

## `allman_braces`

Check allman brace style.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void clear(ref int count) {
// warning: Braces should be on their own line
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

## `always_curly`

Check that if|else|for|foreach|while|do|try|catch are always followed by a BlockStatement { }.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void addBonus(ref int score)
{
	if (score > 0) score++;
	// warning: if must be follow by a BlockStatement aka. { }
}
```

Accepted:

```d
void addBonus(ref int score)
{
	if (score > 0)
	{
		score++;
	}
}
```

## `attribute_line`

Check for function attributes on their own line after the parameter list.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int twice(int value)
pure @safe
// warning: Put the function attributes on the line of its parameter list.
{
	return value * 2;
}
```

Accepted:

```d
int twice(int value) pure @safe
{
	return value * 2;
}
```

## `call_wrap`

Check for calls wrapped inside their arguments instead of before their member chain.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void roundDown(ref int score, int step) { score = score / step * step; }

void update(ref int score)
{
	score.roundDown(
		10);
		// warning: Break the line before the member chain instead of inside the call arguments.
}
```

Accepted:

```d
void roundDown(ref int score, int step) { score = score / step * step; }

void update(ref int score)
{
	score.roundDown(10);
}
```

## `callee_below_caller`

Check for module-level functions declared above the function that first calls them.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int twice(int count) { return count * 2; }
// warning: Function `twice` is declared above its first caller `batchSize`; move it below.

int batchSize() { return twice(8); }
```

Accepted:

```d
int batchSize() { return twice(8); }

int twice(int count) { return count * 2; }
```

## `declaration_spacing`

Check for exactly one blank line around declarations with a body, and at most one elsewhere.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void startTimer() {}
void stopTimer() {}
// warning: Separate this declaration from the previous one with exactly one blank line.
```

Accepted:

```d
void startTimer() {}

void stopTimer() {}
```

## `declare_near_use`

Check for local variables declared far from their first use.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `max_distance` | int | `5` | Maximum number of lines between a local variable declaration and its first use. |

Reported:

```d
size_t countWords(string first, string second)
{
	size_t total;
	// warning: Variable `total` is declared 8 lines before its first use; the maximum is 5.
	import std.algorithm : splitter;
	import std.range : walkLength;

	const prefix = first.splitter.walkLength;
	const suffix = second.splitter.walkLength;

	total = prefix + suffix;
	return total;
}
```

Accepted:

```d
size_t countWords(string first, string second)
{
	import std.algorithm : splitter;
	import std.range : walkLength;

	const prefix = first.splitter.walkLength;
	const suffix = second.splitter.walkLength;

	const total = prefix + suffix;
	return total;
}
```

## `function_attribute`

Checks for poor placement of function attributes.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
struct Counter
{
	int count;

	const int current() { return count; }
	// warning: 'const' is not an attribute of the return type. Place it after the parameter list to clarify.
}
```

Accepted:

```d
struct Counter
{
	int count;

	int current() const { return count; }
}
```

## `if_constraints_indent`

Check indent of if constraints.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int twice(T)(T value)
	if (is(T == int))
	// warning: If constraints should have the same indentation as the function
{
	return value * 2;
}
```

Accepted:

```d
int twice(T)(T value)
if (is(T == int))
{
	return value * 2;
}
```

## `imports_sortedness`

Check for sortedness of imports.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
import std.stdio;
import std.algorithm;
// warning: The imports are not sorted in alphabetical order
```

Accepted:

```d
import std.algorithm;
import std.stdio;
```

## `local_import`

Checks for local imports that are too broad. Only accurate when checking code used with D versions older than 2.071.0.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void report(int count)
{
	import std.stdio;
	// warning: Local imports should specify the symbols being imported to avoid hiding local symbols.
	writeln(count);
}
```

Accepted:

```d
void report(int count)
{
	import std.stdio : writeln;
	writeln(count);
}
```

## `long_line`

Checks for lines longer than `max_line_length` characters.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
enum string exportTimeoutMessage = "The quarterly report could not be generated because the export service did not answer within the configured time limit.";
// warning: Line is longer than 120 characters
```

Accepted:

```d
enum string exportTimeoutMessage = "The quarterly report could not be generated because the export service "
	~ "did not answer within the configured time limit.";
```

## `number_style`

Check number literals for readability.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
enum maxRequests = 10000;
// warning: Use underscores to improve number constant readability.
```

Accepted:

```d
enum maxRequests = 10_000;
```

## `statement_spacing`

Check that control statements are separated from the surrounding statements by a blank line.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int firstScore(int[] scores)
{
	const count = scores.length;
	if (count == 0)
	// warning: Separate this statement from the previous one with a blank line.
		return 0;

	return scores[0];
}
```

Accepted:

```d
int firstScore(int[] scores)
{
	const count = scores.length;

	if (count == 0)
		return 0;

	return scores[0];
}
```
