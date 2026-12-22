# D-Scanner

[![CI status](https://github.com/dlang-community/D-Scanner/actions/workflows/default.yml/badge.svg)](https://github.com/dlang-community/D-Scanner/actions?query=workflow%3A%22run+tests%22)
[![Latest version](https://img.shields.io/dub/v/dscanner.svg)](http://code.dlang.org/packages/dscanner)
[![License](https://img.shields.io/dub/l/dscanner.svg)](http://code.dlang.org/packages/dscanner)

D-Scanner is a tool for analyzing D source code

### Building and installing

First, make sure that you have fetched the upstream: git@github.com:dlang-community/D-Scanner.git

```
git remote add upstream git@github.com:dlang-community/D-Scanner.git
git fetch upstream
```

Secondly, make sure that you have all the source code. Run ```git submodule update --init --recursive```
after cloning the project.

To build D-Scanner, run ```make``` (or the build.bat file on Windows).
The build time can be rather long with the -inline flag on front-end versions
older than 2.066, so you may wish to remove it from the build script. The
makefile has "ldc" and "gdc" targets if you'd prefer to compile with one of these
compilers instead of DMD. To install, simply place the generated binary (in the
"bin" folder) somewhere on your $PATH.

### Testing
Testing does not work with DUB.
Under linux or OSX run the tests with `make test`.
Under Windows run the tests with `build.bat test`.

### Installing with DUB

```sh
> dub fetch dscanner && dub run dscanner
```

## Installing with Docker

With Docker no installation is required:

```sh
docker run --rm -v $(pwd):/src dlangcommunity/dscanner
```

# Usage
The following examples assume that we are analyzing a simple file called helloworld.d

```d
import std.stdio;
void main(string[] args)
{
	writeln("Hello World");
}
```

## Linting

Run

```sh
dscanner
```

inside a project to view a human readable list of issues for every `.d` and
`.di` file in the current folder and all of its subfolders. Hidden folders such
as `.dub` and `.git` are skipped.

The checks come from the `dscanner.yaml` file in the current folder or the
nearest parent folder that has one, so the command works from any subfolder of
a project. If no `dscanner.yaml` is found, D-Scanner prints an error and exits
with status 1.

To lint only some files or folders, pass them to the `lint` command:

```sh
dscanner lint source/
```

`dscanner lint` without paths behaves like `dscanner`. Use `--config` to point
at a configuration file somewhere else.

Diagnostic types can be enabled/disabled using a configuration file, check out
the `--config` argument / `dscanner.yaml` file under
[Configuration](#configuration) for more info.
<!--
IDE list for overview:
code-d has an "insert default dscanner.ini content" command + proprietary
	disabling per-line (we really need to bring that into standard D-Scanner)
-->

## Auto-Fixing issues

Use

```sh
dscanner fix source/
```

to interactively fix all fixable issues within the source directory. Call with
`--applySingle` to automatically apply fixes that don't have multiple automatic
solutions.

## Tooling integration

Many D editors already ship with D-Scanner.

For a CLI / tool parsable output use either

```sh
dscanner -S source/
# or
dscanner --report source/
```

The `--report` switch includes all information, plus cheap to compute autofixes
that are already resolved ahead of time, as well as the names for the autofixes
that need to be resolved using the `--resolveMessage` switch like described
below.

You can also specify custom formats using `-f` / `--errorFormat`, where there
are also built-in formats for GitHub Actions:

```sh
# for GitHub actions: (automatically adds annotations to files in PRs)
dscanner -S -f github source/
# custom format:
dscanner -S -f '{filepath}({line}:{column})[{type}]: {message}' source/
```

To resolve automatic issue fixes for a given location use

```sh
# collecting automatic issue fixes
# --resolveMessage <line>:<column> <filename>
dscanner --resolveMessage 11:3 file.d
# --resolveMessage b<byteIndex> <filename>
dscanner --resolveMessage b512 file.d
# <filename> may be omitted to read from stdin
```

outputs JSON:

```json
// list of available auto-fixes at the given location
[
	{
		"name": "Make function const",
		// byte range `[start, end)` what code to replace
		// this is sorted by range[0]
		"replacements": [
			// replace: range[0] < range[1], newText != ""
			{"range": [10, 14], "newText": "const "},
			// insert: range[0] == range[1], newText != ""
			{"range": [20, 20], "newText": "auto"},
			// remove: range[0] < range[1], newText == ""
			{"range": [30, 40], "newText": ""},
		]
	}
]
```

Algorithm to apply replacements:
```d
foreach_reverse (r; replacements)
	codeBytes = codeBytes[0 .. r.range[0]] ~ r.newText ~ codeBytes[r.range[1] .. $];
```

Replacements are non-overlapping, sorted by `range[0]` in ascending order. When
combining multiple different replacements, you first need to sort them by
`range[0]` to apply using the algorithm above.

## Other features

### Token Count
The "--tokenCount" or "-t" option prints the number of tokens in the given file

	$ dscanner --tokenCount helloworld.d
	20

### Import Listing
The "--imports" or "-i" option prints a listing of modules imported by the given
source file.

	$ dscanner --imports helloworld.d
	std.stdio

Passing "-I" arguments (import locations) will cause D-Scanner to also attempt
to resolve the locations of the imported modules.

    $ dscanner --imports helloworld.d -I ~/.dvm/compilers/dmd-2.071.1-b2/src/phobos/ -I ~/.dvm/compilers/dmd-2.071.1-b2/src/druntime/src/
	/home/brian/.dvm/compilers/dmd-2.071.1-b2/src/phobos/std/stdio.d

Remember to pass map the import locations when you use Docker:

	docker run --rm -v $(pwd):/src -v /usr/include/dlang/dmd:/d dlangcommunity/dscanner --imports helloworld.d -I/d
	/d/std/stdio.d

The "--recursiveImports" option is similar to "--imports", except that it lists
imports of imports (and so on) recursively. The recursive import option requires
import paths to be specified in order to work correctly.

Limitations:
* The import listing feature DOES NOT IGNORE imports that may be unused to to `version` or `static if`.
* The import listing DOES NOT INCLUDE imports introduced by mixins.

### Syntax Check
The "--syntaxCheck" or "-s" option prints a listing of any errors or warnings found
while lexing or parsing the given source file. It does not do any semantic
analysis and it does not compile the code. The format of the errors or
warnings can be configured with the "--errorFormat" or "-f" option.

### Style Check
The "--styleCheck" or "-S" option runs some basic static analysis checks against
the given source files, the sources contained in the given folders, or the sources contained in the current working directory (when nothing is supplied).
The format of the errors or warnings can be configured with the "--errorFormat" or "-f" option.

#### Skip style checks in the tests
Static checks in the unit tests can produce irrelevant warnings. For example,
it's legit to declare a variable that's not used if the goal is to verify that
a templatized function can be instantiated by inference of the type of this variable.
To avoid these cases, it's possible to pass the "--skipTests" option.

#### Configuration
Checks are configured in a `dscanner.yaml` file, placed for example in the root
directory of your project. D-Scanner uses the `dscanner.yaml` of the working
directory or of its nearest parent. The `--config` option points at a file
somewhere else.

```yaml
format:
  indentation: space
  indentation_width: 2
  brace_style: otbs

checks:
  style:
    enabled: true

  long_line:
    enabled: true
    skip_tests: true

  raw_loop:
    enabled: true
    functions: [map, filter, each]
    include: [geo.algo.]
    exclude: [geo.algo.clipper2.]
```

Every check is a block with an `enabled` setting. `skip_tests: true` runs the
check everywhere except in unittest code, which is useful because checks in unit
tests can produce irrelevant warnings: it is legit, for example, to declare an
unused variable to verify that a template can be instantiated. The "--skipTests"
option does the same for every enabled check.

`include` and `exclude` select the modules a check runs in. Each item matches
any module whose name contains it, so `std.` matches every module of `std` and
`.bar` matches `foo.bar`. A check with an `include` list runs only in the
matching modules, and `exclude` takes precedence over `include`.

A check that the file leaves out keeps its default, and so does every setting
that a block leaves out. A setting or check that D-Scanner does not know is an
error, reported with its line and column.

Running `dscanner --defaultConfig` writes a `dscanner.yaml` with every check and
setting at its default and prints the location of the file.

##### Projects with a dscanner.ini
A `dscanner.ini` still works: D-Scanner reads it when the folder has no
`dscanner.yaml`. Running `dscanner --convertConfig` writes the `dscanner.yaml`
that behaves like the `dscanner.ini` of the working directory or of its nearest
parent, next to that file. A `dscanner.ini` keeps the formatting defaults it
always had (tabs, width 4, `allman`), and the converted file states them.

#### Configuration reference
This reference and the files it links to are generated from the D-Scanner
sources with `dscanner --configReference README.md`, and every example in those
files is run by the unit tests.

<!-- config-reference:start -->
### The `format` block

| Setting | Type | Default | Description |
|---|---|---|---|
| `max_line_length` | int | `120` | The maximum line length used in `long_line`. |
| `brace_style` | string | `otbs` | Formatting brace style for automatic fixes (allman, otbs, stroustrup, knr) |
| `indentation` | string | `space` | Formatting indentation style for automatic fixes (tab, space) |
| `indentation_width` | int | `2` | Formatting indentation width for automatic fixes (space count, otherwise how wide a tab is) |
| `eol` | string | `lf` | Formatting line ending character (lf, cr, crlf) |

### The `checks` block

Every check is a block with an `enabled` setting. A check that the file leaves out keeps its default. The checks are grouped below, and each group has a file that lists the settings of its checks, with an example of the code each check reports and of the code it accepts.

#### [Bugs and suspicious code](docs/checks/bugs.md)

Code that is likely wrong or that behaves differently from how it reads.

[`asm_style`](docs/checks/bugs.md#asm_style) · [`auto_function`](docs/checks/bugs.md#auto_function) · [`auto_ref_assignment`](docs/checks/bugs.md#auto_ref_assignment) · [`backwards_range`](docs/checks/bugs.md#backwards_range) · [`body_on_disabled_func`](docs/checks/bugs.md#body_on_disabled_func) · [`builtin_property_names`](docs/checks/bugs.md#builtin_property_names) · [`catch_control_flow`](docs/checks/bugs.md#catch_control_flow) · [`constructor`](docs/checks/bugs.md#constructor) · [`delete`](docs/checks/bugs.md#delete) · [`exception`](docs/checks/bugs.md#exception) · [`http_timeout`](docs/checks/bugs.md#http_timeout) · [`if_else_same`](docs/checks/bugs.md#if_else_same) · [`incorrect_infinite_range`](docs/checks/bugs.md#incorrect_infinite_range) · [`label_var_same_name`](docs/checks/bugs.md#label_var_same_name) · [`lambda_return`](docs/checks/bugs.md#lambda_return) · [`length_subtraction`](docs/checks/bugs.md#length_subtraction) · [`logical_precedence`](docs/checks/bugs.md#logical_precedence) · [`mismatched_args`](docs/checks/bugs.md#mismatched_args) · [`object_const`](docs/checks/bugs.md#object_const) · [`opequals_tohash`](docs/checks/bugs.md#opequals_tohash) · [`static_if_else`](docs/checks/bugs.md#static_if_else) · [`trust_too_much`](docs/checks/bugs.md#trust_too_much) · [`unused_result`](docs/checks/bugs.md#unused_result) · [`useless_assert`](docs/checks/bugs.md#useless_assert) · [`vcall_in_ctor`](docs/checks/bugs.md#vcall_in_ctor)

#### [Unused and redundant code](docs/checks/unused.md)

Code that can be removed without changing what the program does.

[`could_be_immutable`](docs/checks/unused.md#could_be_immutable) · [`final_attribute`](docs/checks/unused.md#final_attribute) · [`redundant_attributes`](docs/checks/unused.md#redundant_attributes) · [`redundant_parens`](docs/checks/unused.md#redundant_parens) · [`redundant_storage_classes`](docs/checks/unused.md#redundant_storage_classes) · [`unused_imports`](docs/checks/unused.md#unused_imports) · [`unused_label`](docs/checks/unused.md#unused_label) · [`unused_parameter`](docs/checks/unused.md#unused_parameter) · [`unused_variable`](docs/checks/unused.md#unused_variable) · [`useless_initializer`](docs/checks/unused.md#useless_initializer)

#### [Formatting and layout](docs/checks/formatting.md)

Where braces, blank lines, attributes and declarations go.

[`alias_syntax`](docs/checks/formatting.md#alias_syntax) · [`allman_braces`](docs/checks/formatting.md#allman_braces) · [`always_curly`](docs/checks/formatting.md#always_curly) · [`attribute_line`](docs/checks/formatting.md#attribute_line) · [`call_wrap`](docs/checks/formatting.md#call_wrap) · [`callee_below_caller`](docs/checks/formatting.md#callee_below_caller) · [`declaration_spacing`](docs/checks/formatting.md#declaration_spacing) · [`declare_near_use`](docs/checks/formatting.md#declare_near_use) · [`function_attribute`](docs/checks/formatting.md#function_attribute) · [`if_constraints_indent`](docs/checks/formatting.md#if_constraints_indent) · [`imports_sortedness`](docs/checks/formatting.md#imports_sortedness) · [`local_import`](docs/checks/formatting.md#local_import) · [`long_line`](docs/checks/formatting.md#long_line) · [`number_style`](docs/checks/formatting.md#number_style) · [`statement_spacing`](docs/checks/formatting.md#statement_spacing)

#### [Naming](docs/checks/naming.md)

Names of modules, types, functions and variables.

[`module_name_matches_file`](docs/checks/naming.md#module_name_matches_file) · [`negative_names`](docs/checks/naming.md#negative_names) · [`style`](docs/checks/naming.md#style) · [`vague_names`](docs/checks/naming.md#vague_names)

#### [Complexity and control flow](docs/checks/complexity.md)

Functions that branch, nest or chain more than a reader can follow.

[`cyclomatic_complexity`](docs/checks/complexity.md#cyclomatic_complexity) · [`early_return`](docs/checks/complexity.md#early_return) · [`else_if_chain`](docs/checks/complexity.md#else_if_chain) · [`enforce`](docs/checks/complexity.md#enforce) · [`max_boolean_operators`](docs/checks/complexity.md#max_boolean_operators) · [`member_chain`](docs/checks/complexity.md#member_chain) · [`nested_if`](docs/checks/complexity.md#nested_if) · [`nested_loop`](docs/checks/complexity.md#nested_loop) · [`param_mutation`](docs/checks/complexity.md#param_mutation) · [`polymorphism`](docs/checks/complexity.md#polymorphism)

#### [Design and structure](docs/checks/design.md)

How modules, types and parameters are divided.

[`cross_layer_import`](docs/checks/design.md#cross_layer_import) · [`duplicate_code`](docs/checks/design.md#duplicate_code) · [`explicit_return_type`](docs/checks/design.md#explicit_return_type) · [`feature_envy`](docs/checks/design.md#feature_envy) · [`flag_params`](docs/checks/design.md#flag_params) · [`forbidden_imports`](docs/checks/design.md#forbidden_imports) · [`forwarding_class`](docs/checks/design.md#forwarding_class) · [`hidden_concept`](docs/checks/design.md#hidden_concept) · [`hybrid_class`](docs/checks/design.md#hybrid_class) · [`parameter_clump`](docs/checks/design.md#parameter_clump) · [`public_import_only_module`](docs/checks/design.md#public_import_only_module)

#### [Tests](docs/checks/tests.md)

How unit tests are named, written and annotated.

[`assert_without_msg`](docs/checks/tests.md#assert_without_msg) · [`explicitly_annotated_unittests`](docs/checks/tests.md#explicitly_annotated_unittests) · [`max_asserts`](docs/checks/tests.md#max_asserts) · [`nondeterministic_tests`](docs/checks/tests.md#nondeterministic_tests) · [`test_conditionals`](docs/checks/tests.md#test_conditionals) · [`test_imports_subject`](docs/checks/tests.md#test_imports_subject) · [`test_loops`](docs/checks/tests.md#test_loops) · [`test_name_should`](docs/checks/tests.md#test_name_should) · [`unittest_string_name`](docs/checks/tests.md#unittest_string_name)

#### [Documentation and comments](docs/checks/documentation.md)

Doc comments on public declarations and the comments inside the code.

[`closing_brace_comment`](docs/checks/documentation.md#closing_brace_comment) · [`commented_code`](docs/checks/documentation.md#commented_code) · [`has_public_example`](docs/checks/documentation.md#has_public_example) · [`max_comment_lines`](docs/checks/documentation.md#max_comment_lines) · [`properly_documented_public_functions`](docs/checks/documentation.md#properly_documented_public_functions) · [`undocumented_declaration`](docs/checks/documentation.md#undocumented_declaration)

#### [Performance](docs/checks/performance.md)

Hidden allocations and indirection in code that has to be fast.

[`append_in_loop`](docs/checks/performance.md#append_in_loop) · [`array_iteration`](docs/checks/performance.md#array_iteration) · [`enum_array_literal`](docs/checks/performance.md#enum_array_literal) · [`missing_nogc`](docs/checks/performance.md#missing_nogc) · [`non_final_class`](docs/checks/performance.md#non_final_class) · [`raw_loop`](docs/checks/performance.md#raw_loop)
<!-- config-reference:end -->

#### Wishlist

[See this list of open issues](https://github.com/Hackerpilot/Dscanner/issues?q=is%3Aopen+is%3Aissue+label%3Aenhancement) for the wishlist.

### Reports
The "--report" option writes a JSON report on the static analysis checks
document above to standard output. This file is usually used by the D plugin for
SonarQube located [here](https://github.com/economicmodeling/sonar-d-plugin).

Using option "--reportFormat sonarQubeGenericIssueData" a report in a sonar-scanner
supported [Generic Issue Data format](https://docs.sonarqube.org/latest/analysis/generic-issue/) can be created.

    $ dscanner --reportFormat sonarQubeGenericIssueData . > sonar-generic-issue-data.json

Reference the report filename in sonar-project.properties using key "sonar.externalIssuesReportPaths"

    sonar.externalIssuesReportPaths=sonar-generic-issue-data.json

### Find Declaration
Ack, grep, and The Silver Searcher are useful for finding usages of symbols, but
their signal to noise ratio is not very good when searching for a symbol's
declaration. The "--declaration" or "-d" options allow you to search for a
symbols declaration. For example:

	$ dscanner -d TokenStructure
	./libdparse/src/std/lexer.d(248:8)

### Line of Code Count
The "--sloc" or "-l" option prints the number of lines of code in the file.
Instead of simply printing the number of line breaks, this counts the number of
semicolon, while, if, do, else, switch, for, foreach, foreach\_reverse, default,
and case tokens in the file.

	$ ./dscanner --sloc helloworld.d
	2

### Syntax Highlighting
The "--highlight" option prints the given source file as syntax-highlighted HTML
to the standard output. The CSS styling uses the [Solarized](http://ethanschoonover.com/solarized)
color scheme by default, but can be customised using the "--theme" option.

The following themes are available:

- `solarized`
- `solarized-dark`
- `gruvbox`
- `gruvbox-dark`

	No example. It would take up too much space

### CTAGS Output
The "--ctags" or "-c" option generates CTAGS information and writes it to the
standard output. Directory arguments are scanned recursively for `.d` and `.di`
files.

	$ dscanner --ctags helloworld.d
	!_TAG_FILE_FORMAT	2
	!_TAG_FILE_SORTED	1
	!_TAG_FILE_AUTHOR	Brian Schott
	!_TAG_PROGRAM_URL	https://github.com/Hackerpilot/Dscanner/
	main	helloworld.d	3;"	f	arity:1

CTAGS output uses the following tag kinds:

* g -- enum declarataion
* e -- enum member
* v -- variable declaration
* i -- interface declaration
* c -- class declaration
* s -- struct declaration
* f -- function declaration
* u -- union declaration
* T -- template declaration
* a -- alias declarataion

More information on the CTAGS format can be found [here](http://ctags.sourceforge.net/FORMAT).

### Etags Output
The `--etags`, `-e`, and `--etagsAll` options are similar to `--ctags` except
that an Emacs-compatible tags file is generated. The `--etagsAll` option
generates tags for private and package declarations in addition to what
`--etags` and `-e` generate.

### Outline
The "--outline" option parses the given D source file and writes an simple
outline of the file's declarations to stdout.

### Configuration

If a `dscanner.yaml` file is located in the working directory or any of its
parents, it overrides any other configuration files. A folder that has no
`dscanner.yaml` may hold a `dscanner.ini`, which is used the same way.

`dscanner` and `dscanner lint` require such a file, or the `--config` option,
and fail when there is none.

The other commands, such as `--styleCheck` and `--report`, fall back to the
configuration file in `$HOME/.config/dscanner`. Run `--defaultConfig` to
generate it.

The `--config` option allows one to use a custom configuration file path. See
[Configuration](#configuration) for the settings.

### AST Dump
The "--ast" or "--xml" options will dump the complete abstract syntax tree of
the given source file to standard output in XML format.

```sh
$ dscanner --ast helloworld.d
```

```xml
<module>
<declaration>
<importDeclaration>
<singleImport>
<identifierChain>
<identifier>std</identifier>
<identifier>stdio</identifier>
</identifierChain>
</singleImport>
</importDeclaration>
</declaration>
<declaration>
<functionDeclaration line="3">
<name>main</name>
<type pretty="void">
<type2>
void
</type2>
</type>
<parameters>
<parameter>
<name>args</name>
<type pretty="string[]">
<type2>
<symbol>
<identifierOrTemplateChain>
<identifierOrTemplateInstance>
<identifier>string</identifier>
</identifierOrTemplateInstance>
</identifierOrTemplateChain>
</symbol>
</type2>
<typeSuffix type="[]"/>
</type>
<identifier>args</identifier>
</parameter>
</parameters>
<functionBody>
<blockStatement>
<declarationsAndStatements>
<declarationOrStatement>
<statement>
<statementNoCaseNoDefault>
<expressionStatement>
<expression>
<assignExpression>
<functionCallExpression>
<unaryExpression>
<primaryExpression>
<identifierOrTemplateInstance>
<identifier>writeln</identifier>
</identifierOrTemplateInstance>
</primaryExpression>
</unaryExpression>
<arguments>
<argumentList>
<assignExpression>
<primaryExpression>
<stringLiteral>Hello World</stringLiteral>
</primaryExpression>
</assignExpression>
</argumentList>
</arguments>
</functionCallExpression>
</assignExpression>
</expression>
</expressionStatement>
</statementNoCaseNoDefault>
</statement>
</declarationOrStatement>
</declarationsAndStatements>
</blockStatement>
</functionBody>
</functionDeclaration>
</declaration>
</module>
```

For more readable output, pipe the command through [xmllint](http://xmlsoft.org/xmllint.html)
using its formatting switch.

	$ dscanner --ast helloworld.d | xmllint --format -

Selecting modules for a specific check
--------------------------------------

In a `dscanner.yaml`, the `include` and `exclude` settings of a check select its modules.
In a `dscanner.ini`, it is possible to create a new section `analysis.config.ModuleFilters`.
In this optional section a comma-separated list of inclusion and exclusion selectors can
be specified for every check on which selective filtering should be applied.
These given selectors match on the module name and partial matches (`std.` or `.foo.`) are possible.
Moreover, every selectors must begin with either `+` (inclusion) or `-` (exclusion).
Exclusion selectors take precedence over all inclusion operators.
Of course, for every check a different selector set can given:

```ini
[analysis.config.ModuleFilters]
final_attribute_check = "+std.foo,+std.bar"
useless_initializer = "-std."
```

A few examples:

- `+std.`: Includes all modules matching `std.`
- `+std.bitmanip,+std.json`: Applies the check only for these two modules
- `-std.bitmanip,-std.json`: Applies the check for all modules, but these two
- `+.bar`: Includes all modules matching `.bar` (e.g. `foo.bar`, `a.b.c.barros`)
- `-etc.`: Excludes all modules from `.etc`
- `+std,-std.internal`: Includes entire `std`, except for the internal modules
