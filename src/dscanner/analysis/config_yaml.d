module dscanner.analysis.config_yaml;

import dscanner.analysis.config;
import dyaml : Loader, Node, NodeType, YAMLException;
import inifiled : INI;
import std.algorithm : canFind, endsWith, filter, find, map, startsWith;
import std.array : appender, join, split;
import std.conv : to;
import std.format : format;
import std.traits : FieldNameTuple, getUDAs, hasUDA;

/// Selects which settings to include in serialized YAML.
enum YamlSettings
{
	/// Emit every setting.
	all,
	/// Emit settings that differ from the defaults.
	changes
}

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
immutable CheckInfo[] CHECKS = ConfigurationSchema.checkInfos();

/// Every setting of the `format` block
immutable OptionInfo[] FORMAT_OPTIONS = ConfigurationSchema.formatInfos();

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

private struct ConfigurationSchema
{
	static CheckInfo[] checkInfos()
	{
		import std.array : Appender;

		CheckInfo[] checks;

		checks.reserve(FieldNameTuple!StaticAnalysisConfig.length);

		static foreach (field; FieldNameTuple!StaticAnalysisConfig)
		{
			static if (isCheckField!field)
				checks ~= CheckInfo(field.endsWith("_check") ? field[0 .. $ - "_check".length] : field, field,
					getUDAs!(__traits(getMember, StaticAnalysisConfig, field), INI)[0].msg);
		}

		import std.algorithm : countUntil;

		auto options = new Appender!(OptionInfo[])[checks.length];

		static foreach (field; FieldNameTuple!StaticAnalysisConfig)
		{
			static if (hasUDA!(__traits(getMember, StaticAnalysisConfig, field), YamlOption))
			{{
				alias member = __traits(getMember, StaticAnalysisConfig, field);
				enum option = getUDAs!(member, YamlOption)[0];
				const owner = YamlReader.settingIndex(checks, option.check);
				assert(owner >= 0, field ~ " names the unknown check " ~ option.check);
				options[owner].put(OptionInfo(option.name, field, yamlType!(typeof(member))(option),
					getUDAs!(member, INI)[0].msg));
			}}
		}

		foreach (index, ref check; checks)
		{
			check.options = options[index].data;
		}

		return checks;
	}

	static string yamlType(T)(YamlOption option = YamlOption.init)
	{
		static if (is(T == bool))
			return "bool";
		else static if (is(T == int))
			return "int";
		else
			return option.isList ? "list" : "string";
	}

	static OptionInfo[] formatInfos()
	{
		import std.array : appender;

		auto options = appender!(OptionInfo[])();

		static foreach (field; FieldNameTuple!StaticAnalysisConfig)
		{
			static if (hasUDA!(__traits(getMember, StaticAnalysisConfig, field), YamlFormat))
			{{
				alias member = __traits(getMember, StaticAnalysisConfig, field);
				options.put(OptionInfo(getUDAs!(member, YamlFormat)[0].name, field, yamlType!(typeof(member))(),
					getUDAs!(member, INI)[0].msg));
			}}
		}

		return options.data;
	}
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
		if (node.type == type)
		{
			return;
		}

		fail(node, "%s must be a %s".format(what, YamlReader.typeName(type)));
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

		items.reserve(node.length);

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

private struct YamlReader
{
	static string typeName(NodeType type)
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

	static ptrdiff_t settingIndex(Setting)(const Setting[] settings, string name)
	{
		foreach (index, setting; settings)
		{
			if (setting.name == name)
			{
				return index;
			}
		}

		return -1;
	}
}

/// Throws: An exception identifying the file, line and column of an unknown or mistyped YAML setting.
StaticAnalysisConfig parseYamlConfig(string text, string fileName = "dscanner.yaml")
{
	import std.string : strip;

	auto config = yamlDefaultConfig();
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

	const file = YamlFile(fileName);
	file.expect(root, NodeType.mapping, "the configuration");

	foreach (const Node key, const Node value; root)
	{
		switch (key.as!string)
		{
		case "format":
			YamlBlock(file, value).readFormat(config);
			break;
		case "checks":
			YamlBlock(file, value).readChecks(config);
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

private struct YamlBlock
{
	YamlFile file;
	Node node;

	void readFormat(ref StaticAnalysisConfig config)
	{
		file.expect(node, NodeType.mapping, "`format`");

		foreach (const Node key, const Node value; node)
		{
			const name = key.as!string;
			const index = YamlReader.settingIndex(FORMAT_OPTIONS, name);

			if (index < 0)
			{
				file.fail(key, "unknown format setting `%s`; expected one of %s".format(name,
					settingNames(FORMAT_OPTIONS).join(", ")));
			}

			const option = FORMAT_OPTIONS[index];
			const text = file.scalar(value, option.type, "`format.%s`".format(name));
			const allowed = name == "brace_style" ? BRACE_STYLES : name == "indentation" ? INDENTATIONS
				: name == "eol" ? LINE_ENDINGS : null;

			if (allowed.length && !allowed.canFind(text))
			{
				file.fail(value, "`format.%s` must be one of %s".format(name, allowed.join(", ")));
			}

			if (option.type == "int" && text.to!int < 0)
			{
				file.fail(value, "`format.%s` must not be negative".format(name));
			}

			setField(config, option.field, text);
		}
	}

	void readChecks(ref StaticAnalysisConfig config)
	{
		file.expect(node, NodeType.mapping, "`checks`");

		foreach (const Node key, const Node value; node)
		{
			const name = key.as!string;
			const index = YamlReader.settingIndex(CHECKS, name);

			if (index < 0)
			{
				file.fail(key, "unknown check `%s`".format(name));
			}

			YamlBlock(file, value).readCheck(CHECKS[index], key, config);
		}
	}

	void readCheck(const CheckInfo check, const Node name,
		ref StaticAnalysisConfig config)
	{
		const checkName = check.name;
		file.expect(node, NodeType.mapping, "`checks.%s`".format(checkName));
		import std.array : appender;

		bool skipsTests, hasEnabled, isEnabled;
		auto filters = appender!(string[])();

		foreach (const Node key, const Node value; node)
		{
			const setting = key.as!string;
			const what = "`checks.%s.%s`".format(checkName, setting);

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
			case "exclude":
				filters.put(prefixedFilters(file.list(value, what), setting == "include" ? "+" : "-"));
				break;
			default:
				const index = YamlReader.settingIndex(check.options, setting);

				if (index < 0)
				{
					file.fail(key, "unknown setting `%s` for the check `%s`; expected one of %s".format(setting,
						checkName, (COMMON_CHECK_KEYS ~ settingNames(check.options)).join(", ")));
				}

				const option = check.options[index];
				setField(config, option.field, file.scalar(value, option.type, what));
			}
		}

		if (!hasEnabled)
		{
			file.fail(name, "the check `%s` needs an `enabled` setting".format(checkName));
		}

		setField(config, check.field, !isEnabled ? Check.disabled : skipsTests ? Check.skipTests : Check.enabled);
		filtersOf(config, check.field) = filters.data;
	}

	static string[] prefixedFilters(string[] modules, string prefix)
	{
		auto filters = new string[modules.length];

		foreach (index, moduleName; modules)
		{
			filters[index] = prefix ~ moduleName;
		}

		return filters;
	}
}

package string[] settingNames(Setting)(const Setting[] settings)
{
	auto names = new string[settings.length];

	foreach (index, setting; settings)
	{
		names[index] = setting.name;
	}

	return names;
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

/// Converts INI settings to YAML, using the INI defaults for empty formatting values.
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

	return toYaml(config, YamlSettings.changes);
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

/// Serializes all settings or just the differences from the YAML defaults.
string toYaml(const StaticAnalysisConfig config, YamlSettings settings = YamlSettings.all)
{
	import std.array : appender;

	auto formatBlock = appender!(string)();

	const defaults = yamlDefaultConfig();

	foreach (option; FORMAT_OPTIONS)
	{
		const value = getField(config, option.field);

		if (settings == YamlSettings.changes && value == getField(defaults, option.field))
		{
			continue;
		}

		formatBlock.put("  # %s\n  %s: %s\n".format(option.description, option.name, yamlValue(value, option.type)));
	}

	string[] checkBlocks;
	void appendCheck(const CheckInfo check)
	{
		import std.array : appender;

		auto optionLines = appender!(string)();

		foreach (option; check.options)
		{
			const value = getField(config, option.field);

			if (settings == YamlSettings.changes && value == getField(defaults, option.field))
			{
				continue;
			}

			optionLines.put("    # %s\n    %s: %s\n".format(option.description, option.name,
				yamlValue(value, option.type)));
		}

		const level = getField(config, check.field);
		const filters = filtersOf(config, check.field);
		const isDefault = level == getField(defaults, check.field)
			&& !optionLines.data.length && !YamlWriter.hasModuleFilters(filters);

		if (settings == YamlSettings.changes && isDefault)
		{
			return;
		}

		auto checkBlock = appender!string("  # %s\n  %s:\n    enabled: %s\n".format(check.description, check.name,
			level != Check.disabled));

		if (level == Check.skipTests || settings == YamlSettings.all)
		{
			checkBlock.put("    skip_tests: %s\n".format(level == Check.skipTests));
		}

		checkBlock.put(optionLines.data);

		foreach (key; ["include", "exclude"])
		{
			const prefix = key == "include" ? '+' : '-';
			const modules = YamlWriter.modulesForPrefix(filters, prefix);

			if (modules.length)
			{
				checkBlock.put("    %s: %s\n".format(key, yamlValue(modules, "list")));
			}
		}

		checkBlocks ~= checkBlock.data;
	}

	foreach (check; CHECKS)
	{
		appendCheck(check);
	}

	return (formatBlock.data.length
		? "# Formatting that `dscanner fix` writes\nformat:\n" ~ formatBlock.data ~ "\n" : "")
		~ (checkBlocks.length ? "checks:\n" ~ checkBlocks.join("\n") : "");
}

private struct YamlWriter
{
	static bool hasModuleFilters(const string[] filters)
	{
		foreach (entry; filters)
		{
			if (entry.length > 1)
			{
				return true;
			}
		}

		return false;
	}

	static string modulesForPrefix(const string[] filters, char prefix)
	{
		auto modules = appender!(string[])();

		foreach (entry; filters)
		{
			if (entry.length > 1 && entry[0] == prefix)
			{
				modules.put(entry[1 .. $]);
			}
		}

		return modules.data.join(",");
	}

	static string yamlScalar(string value, string type)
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
}

package string yamlValue(string value, string type)
{
	if (type != "list")
	{
		return YamlWriter.yamlScalar(value, type);
	}

	auto items = appender!(string[])();

	foreach (item; value.split(","))
	{
		if (item.length)
		{
			items.put(YamlWriter.yamlScalar(item, "string"));
		}
	}

	return "[" ~ items.data.join(", ") ~ "]";
}

version (unittest)
{
	import std.exception : collectExceptionMsg;

	private string differences(const StaticAnalysisConfig first, const StaticAnalysisConfig second)
	{
		import std.array : appender;

		auto fields = appender!(string[])();

		static foreach (name; FieldNameTuple!StaticAnalysisConfig)
		{
			if (__traits(getMember, first, name) != __traits(getMember, second, name))
			{
				fields.put("%s: %s / %s".format(name, __traits(getMember, first, name),
					__traits(getMember, second, name)));
		}
			}

		return fields.data.join("\n");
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
	assert(differences(parseYamlConfig(toYaml(config, YamlSettings.changes)), config) == "");
}

/// Writing only the changes of an untouched configuration gives an empty text
unittest
{
	assert(toYaml(yamlDefaultConfig(), YamlSettings.changes) == "");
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
