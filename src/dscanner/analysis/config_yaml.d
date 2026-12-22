module dscanner.analysis.config_yaml;

import dscanner.analysis.config;
import dyaml : Loader, Node, NodeType, YAMLException;
import inifiled : INI;
import std.algorithm : canFind, endsWith, filter, find, map, startsWith;
import std.array : array, join, split;
import std.conv : to;
import std.format : format;
import std.traits : FieldNameTuple, getUDAs, hasUDA;

/// A setting inside a check block or inside the `format` block of dscanner.yaml
struct OptionInfo
{
	/// The name of the setting in dscanner.yaml
	string name;

	/// The `StaticAnalysisConfig` field that stores the setting
	string field;

	/// `bool`, `int`, `string` or `list`
	string type;

	/// What the setting does
	string description;
}

/// A check that dscanner.yaml can configure
struct CheckInfo
{
	/// The name of the check block in dscanner.yaml
	string name;

	/// The `StaticAnalysisConfig` field that stores the level of the check
	string field;

	/// What the check reports
	string description;

	/// The settings of the check besides `enabled`, `skip_tests`, `include` and `exclude`
	OptionInfo[] options;
}

/// Every check that dscanner.yaml accepts, in the order of `StaticAnalysisConfig`
immutable CheckInfo[] CHECKS = checkInfos();

/// Every setting of the `format` block
immutable OptionInfo[] FORMAT_OPTIONS = formatInfos();

/// The settings every check block accepts
immutable string[] COMMON_CHECK_KEYS = ["enabled", "skip_tests", "include", "exclude"];

private enum string[] BRACE_STYLES = ["allman", "otbs", "stroustrup", "knr"];
private enum string[] INDENTATIONS = ["tab", "space"];
private enum string[] LINE_ENDINGS = ["lf", "cr", "crlf"];

private template isCheckField(string field)
{
	alias member = __traits(getMember, StaticAnalysisConfig, field);
	enum isCheckField = is(typeof(member) == string) && !hasUDA!(member, YamlOption)
		&& !hasUDA!(member, YamlFormat) && !hasUDA!(member, YamlAbsent);
}

private CheckInfo[] checkInfos()
{
	CheckInfo[] checks;

	static foreach (field; FieldNameTuple!StaticAnalysisConfig)
	{
		static if (isCheckField!field)
			checks ~= CheckInfo(field.endsWith("_check") ? field[0 .. $ - "_check".length] : field, field,
				getUDAs!(__traits(getMember, StaticAnalysisConfig, field), INI)[0].msg);
	}

	static foreach (field; FieldNameTuple!StaticAnalysisConfig)
	{
		static if (hasUDA!(__traits(getMember, StaticAnalysisConfig, field), YamlOption))
		{{
			alias member = __traits(getMember, StaticAnalysisConfig, field);
			enum option = getUDAs!(member, YamlOption)[0];
			auto owner = checks.find!(check => check.name == option.check);
			assert(owner.length, field ~ " names the unknown check " ~ option.check);
			owner[0].options ~= OptionInfo(option.name, field, yamlType!(typeof(member))(option.isList),
				getUDAs!(member, INI)[0].msg);
		}}
	}

	return checks;
}

private string yamlType(T)(bool isList)
{
	static if (is(T == bool))
		return "bool";
	else static if (is(T == int))
		return "int";
	else
		return isList ? "list" : "string";
}

private OptionInfo[] formatInfos()
{
	OptionInfo[] options;

	static foreach (field; FieldNameTuple!StaticAnalysisConfig)
	{
		static if (hasUDA!(__traits(getMember, StaticAnalysisConfig, field), YamlFormat))
		{{
			alias member = __traits(getMember, StaticAnalysisConfig, field);
			options ~= OptionInfo(getUDAs!(member, YamlFormat)[0].name, field, yamlType!(typeof(member))(false),
				getUDAs!(member, INI)[0].msg);
		}}
	}

	return options;
}

private struct YamlFile
{
	string name;

	noreturn fail(const Node node, string message) const
	{
		const mark = node.startMark;
		throw new Exception("%s(%s:%s): %s".format(name, mark.line + 1, mark.column + 1, message));
	}

	void expect(const Node node, NodeType type, string what) const
	{
		if (node.type != type)
		{
			fail(node, "%s must be a %s".format(what, typeName(type)));
		}
	}

	string scalar(const Node node, string type, string what) const
	{
		final switch (type)
		{
		case "bool":
			expect(node, NodeType.boolean, what);
			break;
		case "int":
			expect(node, NodeType.integer, what);
			break;
		case "string":
			expect(node, NodeType.string, what);
			break;
		case "list":
			return list(node, what).join(",");
		}

		return node.as!string;
	}

	string[] list(const Node node, string what) const
	{
		expect(node, NodeType.sequence, what);
		string[] items;

		foreach (const Node item; node)
		{
			if (item.type != NodeType.string && item.type != NodeType.integer)
			{
				fail(item, "every item of %s must be a string".format(what));
			}

			if (item.as!string.canFind(","))
			{
				fail(item, "an item of %s must not contain a comma".format(what));
			}

			items ~= item.as!string;
		}

		return items;
	}
}

private string typeName(NodeType type)
{
	switch (type)
	{
	case NodeType.boolean:
		return "boolean (true or false)";
	case NodeType.integer:
		return "whole number";
	case NodeType.sequence:
		return "list";
	case NodeType.mapping:
		return "block of settings";
	default:
		return "string";
	}
}

/**
 * Reads the text of a dscanner.yaml.
 * Throws: Exception naming the file, line and column of the first setting that is unknown or has the wrong type.
 */
StaticAnalysisConfig parseYamlConfig(string text, string fileName = "dscanner.yaml")
{
	import std.string : strip;

	auto config = yamlDefaultConfig();
	const file = YamlFile(fileName);
	Node root;

	try
	{
		auto loader = Loader.fromString(text, fileName);

		if (loader.empty)
		{
			return config;
		}

		root = loader.load();
	}
	catch (YAMLException error)
	{
		throw new Exception("%s: %s".format(fileName, error.msg.strip));
	}

	if (root.type == NodeType.null_)
	{
		return config;
	}

	file.expect(root, NodeType.mapping, "the configuration");

	foreach (const Node key, const Node value; root)
	{
		switch (key.as!string)
		{
		case "format":
			readFormat(file, value, config);
			break;
		case "checks":
			readChecks(file, value, config);
			break;
		default:
			file.fail(key, "unknown key `%s`; expected `format` or `checks`".format(key.as!string));
		}
	}

	return config;
}

/// The configuration a dscanner.yaml starts from: the built-in check levels with space, 2 and otbs formatting
StaticAnalysisConfig yamlDefaultConfig()
{
	StaticAnalysisConfig config;
	config.brace_style = "otbs";
	config.indentation_style = "space";
	config.indentation_width = 2;
	return config;
}

private void readFormat(const YamlFile file, const Node block, ref StaticAnalysisConfig config)
{
	file.expect(block, NodeType.mapping, "`format`");

	foreach (const Node key, const Node value; block)
	{
		const name = key.as!string;
		auto option = FORMAT_OPTIONS.find!(candidate => candidate.name == name);

		if (!option.length)
		{
			file.fail(key, "unknown format setting `%s`; expected one of %s".format(name,
				FORMAT_OPTIONS.map!(candidate => candidate.name).join(", ")));
		}

		const text = file.scalar(value, option[0].type, "`format.%s`".format(name));
		const allowed = name == "brace_style" ? BRACE_STYLES : name == "indentation" ? INDENTATIONS
			: name == "eol" ? LINE_ENDINGS : null;

		if (allowed.length && !allowed.canFind(text))
		{
			file.fail(value, "`format.%s` must be one of %s".format(name, allowed.join(", ")));
		}

		if (option[0].type == "int" && text.to!int < 0)
		{
			file.fail(value, "`format.%s` must not be negative".format(name));
		}

		setField(config, option[0].field, text);
	}
}

package void setField(ref StaticAnalysisConfig config, string field, string value)
{
	switch (field)
	{
		static foreach (name; FieldNameTuple!StaticAnalysisConfig)
		{
			static if (!is(typeof(__traits(getMember, StaticAnalysisConfig, name)) == ModuleFilters))
			{
	case name:
				__traits(getMember, config, name) = value.to!(typeof(__traits(getMember, config, name)));
				return;
			}
		}

	default:
		assert(false, field);
	}
}

private void readChecks(const YamlFile file, const Node block, ref StaticAnalysisConfig config)
{
	file.expect(block, NodeType.mapping, "`checks`");

	foreach (const Node key, const Node value; block)
	{
		const name = key.as!string;
		auto check = CHECKS.find!(candidate => candidate.name == name);

		if (!check.length)
		{
			file.fail(key, "unknown check `%s`".format(name));
		}

		readCheck(file, check[0], key, value, config);
	}
}

private void readCheck(const YamlFile file, const CheckInfo check, const Node name, const Node block,
	ref StaticAnalysisConfig config)
{
	file.expect(block, NodeType.mapping, "`checks.%s`".format(check.name));
	bool hasEnabled;
	bool isEnabled;
	bool skipsTests;
	string[] filters;

	foreach (const Node key, const Node value; block)
	{
		const setting = key.as!string;
		const what = "`checks.%s.%s`".format(check.name, setting);

		switch (setting)
		{
		case "enabled":
			hasEnabled = true;
			isEnabled = file.scalar(value, "bool", what) == "true";
			break;
		case "skip_tests":
			skipsTests = file.scalar(value, "bool", what) == "true";
			break;
		case "include":
			filters ~= file.list(value, what).map!(item => "+" ~ item).array;
			break;
		case "exclude":
			filters ~= file.list(value, what).map!(item => "-" ~ item).array;
			break;
		default:
			auto option = check.options.find!(candidate => candidate.name == setting);

			if (!option.length)
			{
				file.fail(key, "unknown setting `%s` for the check `%s`; expected one of %s".format(setting,
					check.name, (COMMON_CHECK_KEYS ~ check.options.map!(candidate => candidate.name).array).join(", ")));
			}

			setField(config, option[0].field, file.scalar(value, option[0].type, what));
		}
	}

	if (!hasEnabled)
	{
		file.fail(name, "the check `%s` needs an `enabled` setting".format(check.name));
	}

	setField(config, check.field, !isEnabled ? Check.disabled : skipsTests ? Check.skipTests : Check.enabled);
	filtersOf(config, check.field) = filters;
}

package ref inout(string[]) filtersOf(return ref inout StaticAnalysisConfig config, string field)
{
	switch (field)
	{
		static foreach (name; FieldNameTuple!ModuleFilters)
		{
	case name:
			return __traits(getMember, config.filters, name);
		}

	default:
		assert(false, field);
	}
}

/**
 * Converts a configuration read from a dscanner.ini into the text of a dscanner.yaml that behaves the same.
 * Empty formatting values, which a dscanner.ini may hold, fall back to the dscanner.ini defaults.
 */
string iniConfigToYaml(StaticAnalysisConfig config)
{
	const iniDefaults = defaultStaticAnalysisConfig();

	foreach (option; FORMAT_OPTIONS)
	{
		if (!getField(config, option.field).length)
		{
			setField(config, option.field, getField(iniDefaults, option.field));
	}
		}

	return toYaml(config, true);
}

package string getField(const ref StaticAnalysisConfig config, string field)
{
	switch (field)
	{
		static foreach (name; FieldNameTuple!StaticAnalysisConfig)
		{
			static if (!is(typeof(__traits(getMember, StaticAnalysisConfig, name)) == ModuleFilters))
			{
	case name:
				return __traits(getMember, config, name).to!string;
			}
		}

	default:
		assert(false, field);
	}
}

/**
 * Writes a configuration as the text of a dscanner.yaml.
 * Params:
 *   config = the configuration to write
 *   onlyChanges = leave out every setting that equals its dscanner.yaml default
 */
string toYaml(const StaticAnalysisConfig config, bool onlyChanges = false)
{
	const defaults = yamlDefaultConfig();
	string formatBlock;
	string[] checkBlocks;

	foreach (option; FORMAT_OPTIONS)
	{
		const value = getField(config, option.field);

		if (onlyChanges && value == getField(defaults, option.field))
		{
			continue;
		}

		formatBlock ~= "  # %s\n  %s: %s\n".format(option.description, option.name, yamlValue(value, option.type));
	}

	foreach (check; CHECKS)
	{
		const level = getField(config, check.field);
		const filters = filtersOf(config, check.field).filter!(item => item.length > 1).array;
		string settings;

		foreach (option; check.options)
		{
			const value = getField(config, option.field);

			if (onlyChanges && value == getField(defaults, option.field))
			{
				continue;
			}

			settings ~= "    # %s\n    %s: %s\n".format(option.description, option.name,
				yamlValue(value, option.type));
		}

		if (onlyChanges && level == getField(defaults, check.field) && !settings.length && !filters.length)
		{
			continue;
		}

		auto checkBlock = "  # %s\n  %s:\n    enabled: %s\n".format(check.description, check.name,
			level != Check.disabled);

		if (level == Check.skipTests || !onlyChanges)
		{
			checkBlock ~= "    skip_tests: %s\n".format(level == Check.skipTests);
		}

		checkBlock ~= settings;

		foreach (key; ["include", "exclude"])
		{
			const prefix = key == "include" ? '+' : '-';
			const modules = filters.filter!(item => item[0] == prefix).map!(item => item[1 .. $]).join(",");

			if (modules.length)
			{
				checkBlock ~= "    %s: %s\n".format(key, yamlValue(modules, "list"));
			}
		}

		checkBlocks ~= checkBlock;
	}

	return (formatBlock.length ? "# Formatting that `dscanner fix` writes\nformat:\n" ~ formatBlock ~ "\n" : "")
		~ (checkBlocks.length ? "checks:\n" ~ checkBlocks.join("\n") : "");
}

package string yamlValue(string value, string type)
{
	if (type != "list")
	{
		return yamlScalar(value, type);
	}

	return "[" ~ value.split(",").filter!(item => item.length)
		.map!(item => yamlScalar(item, "string")).join(", ") ~ "]";
}

private string yamlScalar(string value, string type)
{
	import std.regex : ctRegex, matchFirst;

	if (type == "bool" || type == "int")
	{
		return value;
	}

	static immutable reserved = ["true", "false", "null", "yes", "no", "on", "off"];

	if (!value.matchFirst(ctRegex!`^[A-Za-z_][A-Za-z0-9_.!-]*$`).empty && !reserved.canFind(value))
	{
		return value;
	}

	return "'" ~ value.split("'").join("''") ~ "'";
}

version (unittest)
{
	import std.exception : collectExceptionMsg;

	private string differences(const StaticAnalysisConfig first, const StaticAnalysisConfig second)
	{
		string[] fields;

		static foreach (name; FieldNameTuple!StaticAnalysisConfig)
		{
			if (__traits(getMember, first, name) != __traits(getMember, second, name))
			{
				fields ~= "%s: %s / %s".format(name, __traits(getMember, first, name),
					__traits(getMember, second, name));
		}
			}

		return fields.join("\n");
	}

	private string failure(string text)
	{
		return collectExceptionMsg(parseYamlConfig(text));
	}
}

/// A top-level key `rules` is rejected with its position
unittest
{
	assert(failure("rules: {}") == "dscanner.yaml(1:1): unknown key `rules`; expected `format` or `checks`");
}

/// A check named `stile` is rejected as unknown
unittest
{
	assert(failure("checks:\n  stile:\n    enabled: true") == "dscanner.yaml(2:3): unknown check `stile`");
}

/// A check block without `enabled` is rejected
unittest
{
	assert(failure("checks:\n  style:\n    skip_tests: true")
		== "dscanner.yaml(2:3): the check `style` needs an `enabled` setting");
}

/// A check written as `style: enabled` is rejected because it is not a block
unittest
{
	assert(failure("checks:\n  style: enabled") == "dscanner.yaml(2:10): `checks.style` must be a block of settings");
}

/// `enabled: yes please` is rejected because it is not a boolean
unittest
{
	assert(failure("checks:\n  style:\n    enabled: yes please")
		== "dscanner.yaml(3:14): `checks.style.enabled` must be a boolean (true or false)");
}

/// The setting `functions` on the check `style` is rejected with the settings that check accepts
unittest
{
	assert(failure("checks:\n  style:\n    enabled: true\n    functions: [map]")
		== "dscanner.yaml(4:5): unknown setting `functions` for the check `style`; "
		~ "expected one of enabled, skip_tests, include, exclude, module_name_regex");
}

/// `raw_loop.functions: map` is rejected because it is not a list
unittest
{
	assert(failure("checks:\n  raw_loop:\n    enabled: true\n    functions: map")
		== "dscanner.yaml(4:16): `checks.raw_loop.functions` must be a list");
}

/// `long_line.max: wide` style values are rejected when the setting is a whole number
unittest
{
	assert(failure("checks:\n  member_chain:\n    enabled: true\n    max: wide")
		== "dscanner.yaml(4:10): `checks.member_chain.max` must be a whole number");
}

/// The check `float_operator`, which has no effect, is rejected as unknown
unittest
{
	assert(failure("checks:\n  float_operator:\n    enabled: true")
		== "dscanner.yaml(2:3): unknown check `float_operator`");
}

/// `format.brace_style: gnu` is rejected with the allowed styles
unittest
{
	assert(failure("format:\n  brace_style: gnu")
		== "dscanner.yaml(2:16): `format.brace_style` must be one of allman, otbs, stroustrup, knr");
}

/// `format.tabs` is rejected with the settings `format` accepts
unittest
{
	assert(failure("format:\n  tabs: 4") == "dscanner.yaml(2:3): unknown format setting `tabs`; "
		~ "expected one of max_line_length, brace_style, indentation, indentation_width, eol");
}

/// `format.indentation_width: -2` is rejected as negative
unittest
{
	assert(failure("format:\n  indentation_width: -2")
		== "dscanner.yaml(2:22): `format.indentation_width` must not be negative");
}

/// An empty file gives space indentation of width 2 with otbs braces and the built-in check levels
unittest
{
	const config = parseYamlConfig("");

	assert([config.indentation_style, config.indentation_width.to!string, config.brace_style, config.style_check]
		== ["space", "2", "otbs", "enabled"]);
}

/// `enabled: true` with `skip_tests: true` gives skip-unittest, and `enabled: false` wins over `skip_tests`
unittest
{
	const config = parseYamlConfig(
		"checks:\n  style:\n    enabled: true\n    skip_tests: true\n"
		~ "  raw_loop:\n    enabled: false\n    skip_tests: true\n  missing_nogc:\n    enabled: true");

	assert([config.style_check, config.raw_loop_check, config.missing_nogc_check]
		== ["skip-unittest", "disabled", "enabled"]);
}

/// Lists become comma strings, and include and exclude become + and - module filters
unittest
{
	const config = parseYamlConfig(
		"checks:\n  raw_loop:\n    enabled: true\n    functions: [map, filter]\n"
		~ "    include: [geo.algo.]\n    exclude: [geo.algo.clipper2.]\n"
		~ "  member_chain:\n    enabled: true\n    max: 3\nformat:\n  max_line_length: 100");

	assert(config.raw_loop_functions == "map,filter");
	assert(config.filters.raw_loop_check == ["+geo.algo.", "-geo.algo.clipper2."]);
	assert([config.max_member_chain, config.max_line_length] == [3, 100]);
}

/// A configuration written in full reads back unchanged
unittest
{
	auto config = yamlDefaultConfig();
	config.style_check = Check.skipTests;
	config.module_name_regex = `^[a-z']+$`;
	config.non_final_class_extensible = "Base,Layer";
	config.clone_ignore_literals = true;
	config.filters.style_check = ["+geo.", "-geo.svg."];

	assert(differences(parseYamlConfig(toYaml(config)), config) == "");
	assert(differences(parseYamlConfig(toYaml(config, true)), config) == "");
}

/// Writing only the changes of an untouched configuration gives an empty text
unittest
{
	assert(toYaml(yamlDefaultConfig(), true) == "");
}

/// A dscanner.ini with tabs, an empty brace style and one disabled check keeps tabs, width 4 and allman
unittest
{
	auto config = defaultStaticAnalysisConfig();
	config.brace_style = "";
	config.final_attribute_check = Check.disabled;
	config.filters.missing_nogc_check = ["+geo.algo."];
	config.missing_nogc_check = Check.skipTests;

	const yaml = iniConfigToYaml(config);

	assert(yaml == "# Formatting that `dscanner fix` writes\nformat:\n"
		~ "  # Formatting brace style for automatic fixes (allman, otbs, stroustrup, knr)\n  brace_style: allman\n"
		~ "  # Formatting indentation style for automatic fixes (tab, space)\n  indentation: tab\n"
		~ "  # Formatting indentation width for automatic fixes (space count, otherwise how wide a tab is)\n"
		~ "  indentation_width: 4\n\nchecks:\n"
		~ "  # Check for functions not marked @nogc, skipping those whose attributes are inferred\n"
		~ "  missing_nogc:\n    enabled: true\n    skip_tests: true\n    include: [geo.algo.]\n\n"
		~ "  # Check for useless usage of the final attribute\n"
		~ "  final_attribute:\n    enabled: false\n", yaml);
}
