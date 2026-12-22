# Documentation and comments

Doc comments on public declarations and the comments inside the code.

This file is generated with `dscanner --configReference README.md`. Every example in it is run by the unit tests. [Back to the configuration reference](../../README.md#configuration-reference).

[`closing_brace_comment`](#closing_brace_comment) · [`commented_code`](#commented_code) · [`has_public_example`](#has_public_example) · [`max_comment_lines`](#max_comment_lines) · [`properly_documented_public_functions`](#properly_documented_public_functions) · [`undocumented_declaration`](#undocumented_declaration)

## `closing_brace_comment`

Check for comments after closing braces such as } // end if.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void clear(ref int count)
{
	count = 0;
} /* clear */
// warning: Comment after a closing brace; shorten the block or extract a function instead.
```

Accepted:

```d
void clear(ref int count)
{
	count = 0;
}
```

## `commented_code`

Check for comments that contain D code.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
void clear(ref int count)
{
	/* writeln(count); */
	// warning: Comment contains code; delete it, version control remembers.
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

## `has_public_example`

Check public declarations without a documented unittest.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
/// Number of entries in a pair.
int pairSize() { return 2; }
// warning: Public declaration 'pairSize' has no documented example.
```

Accepted:

```d
/// Number of entries in a pair.
int pairSize() { return 2; }

///
unittest { assert(pairSize() == 2); }
```

## `max_comment_lines`

Check for comments longer than the limit set for their kind.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `line` | int | `5` | Maximum number of lines in a // comment run; -1 means unlimited. |
| `block` | int | `5` | Maximum number of lines in a /* */ comment; -1 means unlimited. |
| `nesting` | int | `5` | Maximum number of lines in a /+ +/ comment; -1 means unlimited. |
| `doc_line` | int | `-1` | Maximum number of lines in a /// comment run; -1 means unlimited. |
| `doc_block` | int | `-1` | Maximum number of lines in a /** */ comment; -1 means unlimited. |
| `doc_nesting` | int | `-1` | Maximum number of lines in a /++ +/ comment; -1 means unlimited. |

Reported:

```d
module retry;

/* Requests can time out.
// warning: Comment has 7 lines; the maximum is 5.
 * A timeout may leave the request pending.
 * Keep its identifier for the second attempt.
 * The server can then discard duplicates.
 * Give up after the second attempt.
 */
enum maxAttempts = 2;
```

Accepted:

```d
module retry;

/* Retry once with the same identifier so the server can discard duplicates. */
enum maxAttempts = 2;
```

## `properly_documented_public_functions`

Check for properly documented public functions (Returns, Params)

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
/// Prints the current total.
void report(int total) { import std.stdio; writeln(total); }
// warning: Parameter total isn't documented in the `Params` section.
```

Accepted:

```d
/// Prints the current total.
/// Params:
///     total = Number of entries processed.
void report(int total) { import std.stdio; writeln(total); }
```

## `undocumented_declaration`

Checks for undocumented public declarations.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
int capacity;
// warning: Public declaration 'capacity' is undocumented.
```

Accepted:

```d
/// Maximum number of queued entries.
int capacity;
```
