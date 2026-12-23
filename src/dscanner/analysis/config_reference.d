module dscanner.analysis.config_reference;

import dscanner.analysis.base : AnalysisPhase;

import dscanner.analysis.config;
import dscanner.analysis.config_yaml;
import std.algorithm : canFind, endsWith, findSplit, sort, startsWith;
import std.array : appender, join, replace;
import std.format : format;
import std.string : indexOf, splitLines, strip, stripRight;

/// The line of README.md after which the generated reference starts
enum string REFERENCE_START = "<!-- config-reference:start -->";

/// The line of README.md before which the generated reference ends
enum string REFERENCE_END = "<!-- config-reference:end -->";

/// A group of checks that shares one file under `docs/checks`
struct CheckCategory
{
	/// The name of the file, without `.md`
	string file;

	/// The heading of the group
	string title;

	/// What the checks of the group have in common
	string description;

	/// The dscanner.yaml names of the checks, in alphabetical order
	string[] checks;
}

/// Every check belongs to exactly one of these groups
immutable CheckCategory[] CATEGORIES = [
	CheckCategory("bugs", "Bugs and suspicious code",
		"Code that is likely wrong or that behaves differently from how it reads.", [
		"asm_style", "auto_function", "auto_ref_assignment", "backwards_range", "body_on_disabled_func",
		"builtin_property_names", "catch_control_flow", "constructor", "delete", "exception",
		"http_timeout", "if_else_same", "incorrect_infinite_range", "label_var_same_name", "lambda_return",
		"length_subtraction", "logical_precedence", "mismatched_args", "object_const", "opequals_tohash",
		"static_if_else", "trust_too_much", "unused_result", "useless_assert", "vcall_in_ctor"
	]),
	CheckCategory("unused", "Unused and redundant code",
		"Code that can be removed without changing what the program does.", [
		"could_be_immutable", "final_attribute", "redundant_attributes", "redundant_parens",
			"redundant_storage_classes",
		"unused_imports", "unused_label", "unused_parameter", "unused_variable", "useless_initializer"
	]),
	CheckCategory("formatting", "Formatting and layout", "Where braces, blank lines, attributes and declarations go.", [
		"alias_syntax", "allman_braces", "always_curly", "attribute_line", "call_wrap",
		"callee_below_caller", "declaration_spacing", "declare_near_use", "function_attribute", "if_constraints_indent",
		"imports_sortedness", "local_import", "long_line", "number_style", "statement_spacing"
	]),
	CheckCategory("naming", "Naming", "Names of modules, types, functions and variables.", [
		"module_name_matches_file", "negative_names", "style", "vague_names"
	]),
	CheckCategory("complexity", "Complexity and control flow",
		"Functions that branch, nest or chain more than a reader can follow.", [
		"cyclomatic_complexity", "early_return", "else_if_chain", "enforce", "max_boolean_operators",
		"member_chain", "nested_if", "nested_loop", "param_mutation", "polymorphism"
	]),
	CheckCategory("design", "Design and structure", "How modules, types and parameters are divided.", [
		"cross_layer_import", "duplicate_code", "explicit_return_type", "feature_envy", "flag_params",
		"forbidden_imports", "forwarding_class", "hidden_concept", "hybrid_class", "parameter_clump",
		"public_import_only_module"
	]),
	CheckCategory("tests", "Tests", "How unit tests are named, written and annotated.", [
		"assert_without_msg", "explicitly_annotated_unittests", "max_asserts",
			"nondeterministic_tests", "test_conditionals",
		"test_imports_subject", "test_loops", "test_name_should", "unittest_string_name"
	]),
	CheckCategory("documentation", "Documentation and comments",
		"Doc comments on public declarations and the comments inside the code.", [
		"closing_brace_comment", "commented_code", "has_public_example", "max_comment_lines",
			"properly_documented_public_functions",
		"undocumented_declaration"
	]),
	CheckCategory("performance", "Performance", "Hidden allocations and indirection in code that has to be fast.", [
		"append_in_loop", "array_iteration", "enum_array_literal", "missing_nogc", "non_final_class",
		"raw_loop"
	]),
];

/// The folder of the generated check files, relative to README.md
enum string CHECKS_FOLDER = "docs/checks";

/// The example of a check, read from `docs/examples/<check>.flagged.d`, `.fixed.d`, `.yaml` and `.files`
struct CheckExample
{
	/// The path the example is analysed at and the files beside it, or null when any path works
	string files;

	/// Code the check reports, with a `/+ ^^^ [warn]: message +/` marker under every reported range
	string flagged;

	/// The same code written so that the check reports nothing
	string fixed;

	/// The dscanner.yaml the example needs, or null when enabling the check is enough
	string yaml;

	/// Renders the settings and source examples for a single check.
	string section(const CheckInfo check)
	{
		string[] parts = ["## `%s`".format(check.name), CheckReference.sentence(check.description),
			CheckReference.settingsTable(check)];

		if (yaml.length)
		{
			parts ~= "The example uses this configuration:\n\n```yaml\n%s\n```".format(yaml.strip);
		}

		auto project = exampleFiles(check.name, files);

		if (files.length)
		{
			parts ~= "The example is the file `%s`.".format(project.analysed);
		}

		parts.reserve(parts.length + project.companions.length);

		foreach (path; sort(project.companions.keys))
		{
			parts ~= "The project also holds `%s`:\n\n```%s\n%s\n```".format(path,
				path.endsWith(".json") ? "json" : "d", project.companions[path].strip);
		}

		if (flagged.length)
		{
			parts ~= "Reported:\n\n```d\n%s\n```".format(readableExample(flagged));
		}

		if (fixed.length)
		{
			parts ~= "Accepted:\n\n```d\n%s\n```".format(fixed.strip);
		}

		return parts.join("\n\n");
	}
}

private template exampleFile(string name)
{
	static if (__traits(compiles, import(name)))
		enum string exampleFile = import(name);
	else
		enum string exampleFile = null;
}

/// The configuration that runs only the given check, with the settings of its example
StaticAnalysisConfig exampleConfig(const CheckInfo check, const CheckExample example)
{
	auto config = example.yaml.length ? parseYamlConfig(example.yaml, check.name ~ ".yaml") : yamlDefaultConfig();

	foreach (other; CHECKS)
	{
		if (other.name != check.name)
		{
			setField(config, other.field, Check.disabled);
	}
		}

	if (!example.yaml.length)
	{
		setField(config, check.field, Check.enabled);
	}

	return config;
}

/// Where an example is analysed: its own path and the contents of the files that exist beside it
struct ExampleFiles
{
	/// The path of the example, relative to the project root
	string analysed;

	/// The other files of the project, by path
	string[string] companions;
}

/// The Markdown file of a group: its checks with their settings and examples
string categoryPage(const CheckCategory category)
{
	auto sections = new string[category.checks.length];

	foreach (index, name; category.checks)
	{
		sections[index] = exampleOf(name).section(CheckReference.checkNamed(name));
	}

	return [
		"# " ~ category.title,
		category.description,
		"This file is generated with `dscanner --configReference README.md`. Every example in it is run by "
			~ "the unit tests. [Back to the configuration reference](../../README.md#configuration-reference).",
		CheckReference.checkLinks(category, ""),
		sections.join("\n\n"),
	].join("\n\n") ~ "\n";
}

private struct CheckReference
{
	static string checkLinks(const CheckCategory category, string document)
	{
		auto links = new string[category.checks.length];

		foreach (index, name; category.checks)
		{
			links[index] = "[`%s`](%s#%s)".format(name, document, name);
		}

		return links.join(" · ");
	}

	static immutable(CheckInfo) checkNamed(string name)
	{
		foreach (check; CHECKS)
		{
			if (check.name == name)
			{
				return check;
		}
			}

		assert(false, name);
	}

	static string settingsTable(const CheckInfo check)
	{
		const defaults = yamlDefaultConfig();
		const level = getField(defaults, check.field);

		string[] rows = [
			"| Setting | Type | Default | Description |",
			"|---|---|---|---|",
			"| `enabled` | bool | `%s` | Runs the check |".format(level != Check.disabled),
			"| `skip_tests` | bool | `%s` | Leaves unittest code out of the check |".format(level == Check.skipTests),
			"| `include` | list | `[]` | Runs the check only in modules whose name contains one of these |",
			"| `exclude` | list | `[]` | Leaves out modules whose name contains one of these |",
		];

		rows.reserve(rows.length + check.options.length);

		foreach (option; check.options)
		{
			rows ~= optionRow(option, defaults);
		}

		return rows.join("\n");
	}

	static string optionRow(const OptionInfo option, const ref StaticAnalysisConfig defaults)
	{
		const type = option.type;
		return "| `%s` | %s | `%s` | %s |".format(option.name, type,
			tableCell(yamlValue(getField(defaults, option.field), type)),
			tableCell(sentence(option.description)));
	}

	/// A description that names checks the way dscanner.yaml does and ends with a full stop
	static string sentence(string description)
	{
		import std.regex : ctRegex, replaceAll;

		const text = description.replaceAll(ctRegex!`\b(\w+)_check\b`, "$1").strip;
		return [".", "!", "?", ")"].canFind(text[$ - 1 .. $]) ? text : text ~ ".";
	}

	static string tableCell(string text)
	{
		return text.replace("|", "\\|");
	}
}

/// Turns every `/+ ^^^ [warn]: message +/` marker into a `// warning: message` line under the reported code
string readableExample(string flagged)
{
	import std.array : appender;

	auto lines = appender!(string[])();
	string indentation;
	bool insideMarker;

	foreach (line; flagged.splitLines)
	{
		const trailing = line.findSplit(" // [warn]: ");

		if (!insideMarker && trailing[1].length)
		{
			const code = trailing[0].stripRight;
			lines.put([code, code[0 .. $ - code.strip.length] ~ "// warning: " ~ trailing[2].strip]);
			continue;
		}

		if (!insideMarker && line.stripRight.endsWith("/+"))
		{
			insideMarker = true;
			const code = line.stripRight[0 .. $ - 2].stripRight;
			indentation = code[0 .. $ - code.strip.length];
			lines.put(code);
			continue;
		}

		if (!insideMarker)
		{
			lines.put(line);
			continue;
		}

		const warning = line.findSplit("[warn]: ");

		if (warning[1].length)
		{
			lines.put(indentation ~ "// warning: " ~ warning[2].replace("+/", "").strip);
		}

		insideMarker = !line.canFind("+/");
	}

	return lines.data.join("\n").strip;
}

/// Reads a `.files` manifest with an `analysed: <path>` header and `--- <path>` companion file sections.
ExampleFiles exampleFiles(string check, string description)
{
	import std.array : Appender;

	Appender!string contents;
	string companion;

	auto files = ExampleFiles(check ~ "_example.d");

	foreach (line; description.splitLines)
	{
		if (line.startsWith("analysed: "))
		{
			files.analysed = line["analysed: ".length .. $].strip;
		}
		else if (line.startsWith("--- "))
		{
			companion = line["--- ".length .. $].strip;
			contents = Appender!string.init;
			files.companions[companion] = "";
		}
		else if (companion.length)
		{
			contents.put(line);
			contents.put('\n');
			files.companions[companion] = contents.data;
		}
	}

	return files;
}

/// The example of the check with the given dscanner.yaml name
CheckExample exampleOf(string check)
{
	switch (check)
	{
		static foreach (info; CHECKS)
		{
	case info.name:
			return CheckExample(exampleFile!(info.name ~ ".files"), exampleFile!(info.name ~ ".flagged.d"),
				exampleFile!(info.name ~ ".fixed.d"), exampleFile!(info.name ~ ".yaml"));
		}

	default:
		assert(false, check);
	}
}

/// The text of README.md with the generated reference put between its two marker lines
string withReference(string readme)
{
	const start = readme.indexOf(REFERENCE_START);
	const end = readme.indexOf(REFERENCE_END);
	assert(start != -1 && end > start, "README.md needs the config-reference marker lines");

	return readme[0 .. start + REFERENCE_START.length] ~ "\n" ~ configReference() ~ "\n" ~ readme[end .. $];
}

/// The part of README.md that documents the `format` block and links every check to the file of its group
string configReference()
{
	const defaults = yamlDefaultConfig();
	string[] formatRows = ["| Setting | Type | Default | Description |", "|---|---|---|---|"];

	formatRows.reserve(formatRows.length + FORMAT_OPTIONS.length);

	foreach (option; FORMAT_OPTIONS)
	{
		formatRows ~= CheckReference.optionRow(option, defaults);
	}

	string[] groups;
	groups.reserve(CATEGORIES.length);

	foreach (category; CATEGORIES)
	{
		groups ~= "#### [%s](%s/%s.md)\n\n%s\n\n%s".format(category.title, CHECKS_FOLDER, category.file,
			category.description, CheckReference.checkLinks(category, CHECKS_FOLDER ~ "/" ~ category.file ~ ".md"));
	}

	return [
		"### The `format` block",
		formatRows.join("\n"),
		"### The `checks` block",
		"Every check is a block with an `enabled` setting. A check that the file leaves out keeps its default. "
			~ "The checks are grouped below, and each group has a file that lists the settings of its checks, "
			~ "with an example of the code each check reports and of the code it accepts.",
		groups.join("\n\n"),
	].join("\n\n");
}

/// Every check is in exactly one group, and every group lists its checks in alphabetical order
unittest
{
	import std.algorithm : equal, isSorted;

	assert(checksAreSorted());
	auto grouped = groupedCheckNames();
	auto known = settingNames(CHECKS);
	assert(grouped.sort.equal(known.sort), "CATEGORIES must list every check exactly once");
}

/// A marker under `int x;` becomes a warning comment with the indentation of the code
unittest
{
	const flagged = "void f()\n{\n\tint x; /+\n\t    ^ [warn]: Name `x` is vague. +/\n}\n";

	assert(readableExample(flagged) == "void f()\n{\n\tint x;\n\t// warning: Name `x` is vague.\n}");
}

/// A trailing `// [warn]:` comment becomes a warning line under the code
unittest
{
	assert(readableExample("void run()\n{\n\tif ((ready)) // [warn]: Redundant parenthesis.\n\t\tstart();\n}\n")
		== "void run()\n{\n\tif ((ready))\n\t// warning: Redundant parenthesis.\n\t\tstart();\n}");
}

/// A description with one companion gives the analysed path and the contents of the companion
unittest
{
	auto files = exampleFiles("demo", "analysed: tests/app.d\n--- source/app.d\nmodule app;\n");

	assert(files.analysed == "tests/app.d");
	assert(files.companions == ["source/app.d": "module app;\n"]);
}

/// A check without a description is analysed as `<check>_example.d` with no companions
unittest
{
	auto files = exampleFiles("demo", null);

	assert(files.analysed == "demo_example.d");
	assert(files.companions.length == 0);
}

/// Two markers in one comment become two warning lines
unittest
{
	const flagged = "int x, temp; /+\n    ^ [warn]: first\n       ^^^^ [warn]: second +/";

	assert(readableExample(flagged) == "int x, temp;\n// warning: first\n// warning: second");
}

/// Every check has a flagged and a fixed example
unittest
{

	const missing = missingExamples();
	assert(!missing.length, "Checks without docs/examples files: " ~ missing.join(", "));
}

/// Every flagged example is reported at its markers and every fixed example is accepted
unittest
{

	const failures = allExampleFailures();
	assert(!failures.length, failures.join("\n\n"));
}

version (unittest)
{
	private bool checksAreSorted()
	{
		import std.algorithm : isSorted;

		foreach (category; CATEGORIES)
		{
			if (!category.checks.isSorted)
			{
				return false;
			}
		}

		return true;
	}

	private string[] groupedCheckNames()
	{
		auto names = appender!(string[])();

		foreach (category; CATEGORIES)
		{
			names.put(category.checks);
		}

		return names.data;
	}

	private string[] missingExamples()
	{
		auto missing = appender!(string[])();

		foreach (check; CHECKS)
		{
			if (!hasBothExamples(exampleOf(check.name)))
			{
				missing.put(check.name);
			}
		}

		return missing.data;
	}

	private string[] allExampleFailures()
	{
		auto failures = appender!(string[])();

		foreach (check; CHECKS)
		{
			if (hasBothExamples(exampleOf(check.name)))
			{
				failures.put(exampleFailures(check));
			}
		}

		return failures.data;
	}

	private string[] outdatedPages()
	{
		import std.file : readText;
		import std.path : buildPath;

		auto outdated = appender!(string[])();

		foreach (category; CATEGORIES)
		{
			const path = buildPath(CHECKS_FOLDER, category.file ~ ".md");

			if (readText(path) != categoryPage(category))
			{
				outdated.put(category.file);
			}
		}

		return outdated.data;
	}

	private bool hasBothExamples(const CheckExample example)
	{
		return example.flagged.length && example.fixed.length;
	}

	private string[] exampleFailures(const CheckInfo check)
	{
		import core.exception : AssertError;
		import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, TestProject;
		import std.exception : collectException;

		const example = exampleOf(check.name);
		const config = exampleConfig(check, example);
		auto files = exampleFiles(check.name, example.files);
		string[] failures;

		void checkCode(string kind, string code)
		{
			auto error = collectException!AssertError(
				assertAnalyzerWarningsDMD(code, config, AnalysisPhase.syntax,
					TestProject(files.analysed, files.companions)));

			if (error !is null)
			{
				failures ~= "%s.%s.d: %s".format(check.name, kind, error.msg);
			}
		}

		if (!example.flagged.canFind("[warn]: "))
		{
			failures ~= "%s.flagged.d has no [warn] marker".format(check.name);
		}

		checkCode("flagged", example.flagged);
		checkCode("fixed", example.fixed);
		return failures;
	}
}

/// README.md holds the reference that the configuration generates
unittest
{
	import std.file : readText;

	import std.path : buildPath;

	enum hint = " is out of date; run `dscanner --configReference README.md`";
	const readme = readText("README.md");

	assert(readme == withReference(readme), "README.md" ~ hint);


	const outdated = outdatedPages();
	assert(!outdated.length, outdated.join(", ") ~ hint);
}
