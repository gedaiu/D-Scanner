# Naming

Names of modules, types, functions and variables.

This file is generated with `dscanner --configReference README.md`. Every example in it is run by the unit tests. [Back to the configuration reference](../../README.md#configuration-reference).

[`module_name_matches_file`](#module_name_matches_file) · [`negative_names`](#negative_names) · [`style`](#style) · [`vague_names`](#vague_names)

## `module_name_matches_file`

Check that the module declaration matches the file path.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |

Reported:

```d
module totals;
// warning: Module `totals` does not match the file path `module_name_matches_file_example.d`.
```

Accepted:

```d
module module_name_matches_file_example;
```

## `negative_names`

Check for negatively phrased names such as isNotReady.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `allowed` | list | `[]` | Names the negative_names check accepts. |

Reported:

```d
bool isNotReady;
// warning: Name `isNotReady` is negative; use the positive form and negate at the call site.
```

Accepted:

```d
bool isReady;
```

## `style`

Check variable, class, struct, interface, union, and function names against the Phobos style guide.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `module_name_regex` | string | `'^[\p{Ll}_\d]+$'` | Regular expression that every module and package name must match for style. |

Reported:

```d
int NonMatchingName;
// warning: Variable name 'NonMatchingName' does not match style guidelines.
```

Accepted:

```d
int matchingName;
```

## `vague_names`

Check for vague names such as data, temp or obj.

| Setting | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Runs the check |
| `skip_tests` | bool | `false` | Leaves unittest code out of the check |
| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |
| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |
| `names` | list | `[data, temp, tmp, obj, x, foo, bar, stuff, thing, info]` | Names vague_names reports. |
| `type_suffixes` | list | `[Manager, Helper, Util, Utils, Processor, Handler]` | Type-name suffixes vague_names reports, such as Manager or Helper. |

Reported:

```d
int[] data;
// warning: Name `data` is vague; use a name that says what it holds.
```

Accepted:

```d
int[] scores;
```
