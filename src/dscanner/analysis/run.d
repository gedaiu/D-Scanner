//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.run;

import dparse.ast;
import dparse.lexer;
import dparse.parser;
import dparse.rollback_allocator;

import std.algorithm;
import std.array;
import std.conv;
import std.file : mkdirRecurse;
import std.functional : toDelegate;
import std.path : dirName;
import std.range;
import std.stdio;

import dscanner.analysis.autofix : applyReplacements, withoutOverlaps;
import dscanner.analysis.config;
import dscanner.analysis.base;
import dscanner.analysis.rundmd;
import dscanner.analysis.style;
import dscanner.analysis.enumarrayliteral;
import dscanner.analysis.pokemon;
import dscanner.analysis.del;
import dscanner.analysis.numbers;
import dscanner.analysis.objectconst;
import dscanner.analysis.range;
import dscanner.analysis.ifelsesame;
import dscanner.analysis.constructors;
import dscanner.analysis.unused_variable;
import dscanner.analysis.unused_label;
import dscanner.analysis.unused_parameter;
import dscanner.analysis.opequals_without_tohash;
import dscanner.analysis.length_subtraction;
import dscanner.analysis.builtin_property_names;
import dscanner.analysis.asm_style;
import dscanner.analysis.logic_precedence;
import dscanner.analysis.stats_collector;
import dscanner.analysis.undocumented;
import dscanner.analysis.function_attributes;
import dscanner.analysis.local_imports;
import dscanner.analysis.unmodified;
import dscanner.analysis.redundant_parens;
import dscanner.analysis.mismatched_args;
import dscanner.analysis.label_var_same_name_check;
import dscanner.analysis.line_length;
import dscanner.analysis.auto_ref_assignment;
import dscanner.analysis.incorrect_infinite_range;
import dscanner.analysis.useless_assert;
import dscanner.analysis.alias_syntax_check;
import dscanner.analysis.static_if_else;
import dscanner.analysis.lambda_return_check;
import dscanner.analysis.auto_function;
import dscanner.analysis.imports_sortedness;
import dscanner.analysis.explicitly_annotated_unittests;
import dscanner.analysis.properly_documented_public_functions;
import dscanner.analysis.final_attribute;
import dscanner.analysis.vcall_in_ctor;
import dscanner.analysis.useless_initializer;
import dscanner.analysis.always_curly;
import dscanner.analysis.redundant_attributes;
import dscanner.analysis.has_public_example;
import dscanner.analysis.assert_without_msg;
import dscanner.analysis.if_constraints_indent;
import dscanner.analysis.trust_too_much;
import dscanner.analysis.redundant_storage_class;
import dscanner.analysis.unused_result;
import dscanner.analysis.cyclomatic_complexity;
import dscanner.analysis.body_on_disabled_funcs;
import dscanner.analysis.duplicate_code : CloneCollector;
import dscanner.reports : DScannerJsonReporter, SonarQubeGenericIssueDataReporter;
import dscanner.utils;
import dmd.astcodegen;
import dmd.frontend;
import dmd.globals : global;
import std.exception : enforce;

bool first = true;

version (unittest)
	enum ut = true;
else
	enum ut = false;

void doNothing(string, size_t, size_t, string, bool)
{
}

immutable string defaultErrorFormat = "{filepath}({line}:{column})[{type}]: {message}";

string[string] errorFormatMap()
{
	static string[string] ret;

	if (ret is null)
	{
		ret = [
			"github": "::{type2} file={filepath},line={line},endLine={endLine},col={column},endColumn={endColumn},title={Type2} ({name})::{message}",
			"pretty": "\x1B[1m{filepath}({line}:{column}): {Type2}: \x1B[0m{message} \x1B[2m({name})\x1B[0m{context}{supplemental}",
			"digitalmars": "{filepath}({line},{column}): {Type2}: {message}",
		];
	}

	return ret;
}

void messageFunction(Message message, bool isError)
{
	messageFunctionFormat(defaultErrorFormat, message, isError);
}

void messageFunctionFormat(string format, Message message, bool isError, scope const(ubyte)[] code = null)
{
	bool color = format.canFind("\x1B[");

	if (color)
	{
		version (Windows)
			enableColoredOutput();
	}

	auto s = format.formatBase(message.diagnostic, code, color);

	string formatType(string s, string type, string colorCode)
	{
		import std.ascii : toUpper;
		import std.string : representation;

		string upperFirst(string s) { return s[0].toUpper ~ s[1 .. $]; }
		string upper(string s) { return s.representation.map!(a => toUpper(cast(char) a)).array; }

		string type2 = type;

		if (type2 == "warn")
		{
			type2 = "warning";
		}

		s = s.replace("{type}", color ? (colorCode ~ type ~ "\x1B[m") : type);
		s = s.replace("{Type}", color ? (colorCode ~ upperFirst(type) ~ "\x1B[m") : upperFirst(type));
		s = s.replace("{TYPE}", color ? (colorCode ~ upper(type) ~ "\x1B[m") : upper(type));
		s = s.replace("{type2}", color ? (colorCode ~ type2 ~ "\x1B[m") : type2);
		s = s.replace("{Type2}", color ? (colorCode ~ upperFirst(type2) ~ "\x1B[m") : upperFirst(type2));
		s = s.replace("{TYPE2}", color ? (colorCode ~ upper(type2) ~ "\x1B[m") : upper(type2));

		return s;
	}

	s = formatType(s, isError ? "error" : "warn", isError ? "\x1B[31m" : "\x1B[33m");
	s = s.replace("{name}", message.checkName);
	s = s.replace("{supplemental}", message.supplemental.map!(a => "\n\t"
		~ formatType(format.formatBase(a, code, color), "hint", "\x1B[35m")
			.replace("{name}", "").replace("{supplemental}", "")
			.replace("\n", "\n\t"))
		.join());

	writefln("%s", s);
}

version (Windows)
void enableColoredOutput()
{
	import core.sys.windows.windows : DWORD, ENABLE_VIRTUAL_TERMINAL_PROCESSING,
		GetConsoleMode, GetStdHandle, HANDLE, INVALID_HANDLE_VALUE,
		SetConsoleMode, STD_OUTPUT_HANDLE;

	static bool enabledColor = false;

	if (enabledColor)
	{
		return;
	}

	enabledColor = true;

	// Set output mode to handle virtual terminal sequences
	HANDLE hOut = GetStdHandle(STD_OUTPUT_HANDLE);

	if (hOut == INVALID_HANDLE_VALUE)
	{
		return;
	}

	DWORD dwMode;

	if (!GetConsoleMode(hOut, &dwMode))
	{
		return;
	}

	dwMode |= ENABLE_VIRTUAL_TERMINAL_PROCESSING;

	if (!SetConsoleMode(hOut, dwMode))
	{
		return;
	}
}

private string formatBase(string format, Message.Diagnostic diagnostic, scope const(ubyte)[] code, bool color)
{
	auto s = format;
	s = s.replace("{filepath}", diagnostic.fileName);
	s = s.replace("{line}", to!string(diagnostic.startLine));
	s = s.replace("{column}", to!string(diagnostic.startColumn));
	s = s.replace("{startIndex}", to!string(diagnostic.startIndex));
	s = s.replace("{endLine}", to!string(diagnostic.endLine));
	s = s.replace("{endColumn}", to!string(diagnostic.endColumn));
	s = s.replace("{endIndex}", to!string(diagnostic.endIndex));
	s = s.replace("{message}", diagnostic.message);
	s = s.replace("{context}", diagnostic.formatContext(cast(const(char)[]) code, color));
	return s;
}

private string formatContext(Message.Diagnostic diagnostic, scope const(char)[] code, bool color)
{
	import std.string : indexOf, lastIndexOf;

	if (diagnostic.startIndex >= diagnostic.endIndex || diagnostic.endIndex > code.length
		|| diagnostic.startColumn >= diagnostic.endColumn || diagnostic.endColumn == 0
		|| diagnostic.startColumn == 0)
		{
			return null;
		}

	auto lineStart = code.lastIndexOf('\n', diagnostic.startIndex) + 1;
	auto lineEnd = code.indexOf('\n', diagnostic.endIndex);

	if (lineEnd == -1)
	{
		lineEnd = code.length;
	}

	auto ret = appender!string;
	ret.reserve((lineEnd - lineStart) + diagnostic.endColumn + (color ? 30 : 10));
	ret ~= '\n';

	if (color)
	{
		ret ~= "\x1B[m"; // reset
	}

	ret ~= code[lineStart .. lineEnd].replace('\t', ' ');
	ret ~= '\n';

	if (color)
	{
		ret ~= "\x1B[0;33m"; // reset, yellow
	}

	foreach (_; 0 .. diagnostic.startColumn - 1)
	{
		ret ~= ' ';
	}

	foreach (_; 0 .. diagnostic.endColumn - diagnostic.startColumn)
	{
		ret ~= '^';
	}

	if (color)
	{
		ret ~= "\x1B[m"; // reset
	}

	return ret.data;
}

void messageFunctionJSON(string fileName, size_t line, size_t column, string message, bool)
{
	writeJSON(Message(Message.Diagnostic.from(fileName, [0, 0], line, [column, column], message), "dscanner.syntax"));
}

void writeJSON(Message message)
{
	if (!first)
	{
		writeln(",");
	}
	else
		first = false;

	writeln("    {");
	writeln(`      "key": "`, message.key, `",`);

	if (message.checkName !is null)
	{
		writeln(`      "name": "`, message.checkName, `",`);
	}

	writeln(`      "fileName": "`, message.fileName.replace("\\", "\\\\").replace(`"`, `\"`), `",`);
	writeln(`      "line": `, message.startLine, `,`);
	writeln(`      "column": `, message.startColumn, `,`);
	writeln(`      "index": `, message.startIndex, `,`);
	writeln(`      "endLine": `, message.endLine, `,`);
	writeln(`      "endColumn": `, message.endColumn, `,`);
	writeln(`      "endIndex": `, message.endIndex, `,`);
	writeln(`      "message": "`, message.message.replace("\\", "\\\\").replace(`"`, `\"`), `",`);

	if (message.supplemental.length)
	{
		writeln(`      "supplemental": [`);

		foreach (i, suppl; message.supplemental)
		{
			if (i != 0)
			{
				writeln(",");
			}

			writeln(`        {`);

			if (message.fileName != suppl.fileName)
			{
				writeln(`          "fileName": `, suppl.fileName, `,`);
			}

			if (suppl.message.length)
			{
				writeln(`          "message": `, suppl.message, `,`);
			}

			writeln(`          "line": `, suppl.startLine, `,`);
			writeln(`          "column": `, suppl.startColumn, `,`);
			writeln(`          "endLine": `, suppl.endLine, `,`);
			writeln(`          "endColumn": `, suppl.endColumn);
			write(`        }`);
		}

		if (message.supplemental.length)
		{
			writeln();
		}

		writeln(`      ]`);
	}
	else
		writeln(`      "supplemental": []`);

	write("    }");
}

bool syntaxCheck(string[] fileNames, string errorFormat)
{
	StaticAnalysisConfig config = defaultStaticAnalysisConfig();
	return analyze(fileNames, config, errorFormat);
}

/// Stands in for standard input on disk, so checks can read the source again later
private enum stdinFileName = "stdin.d";

void generateReport(string[] fileNames, const StaticAnalysisConfig config, string reportFile = "")
{
	auto reporter = new DScannerJsonReporter();
	first = true;
	auto statsCollector = new StatsCollector!ASTCodegen();
	auto cloneCollector = new CloneCollector;
	ulong lineOfCodeCount;

	scope (exit)
		removeStdinFile(fileNames);

	foreach (fileName; fileNames)
	{
		auto code = readSourceOrSkip(fileName);

		// Skip files that could not be read and continue with the rest
		if (code.length == 0)
		{
			continue;
		}

		lineOfCodeCount += countLinesOfCode(fileName, code);
		auto dmdModule = parseDmdModule(fileName, cast(string) code);
		dmdModule.accept(statsCollector);
		MessageSet messageSet = analyzeCollecting(fileName, dmdModule, config, cloneCollector);
		reporter.addMessageSet(messageSet);
	}

	foreach (messageSet; cloneCollector.messageSets)
	{
		reporter.addMessageSet(messageSet);
	}

	string reportFileContent = reporter.getContent(statsCollector, lineOfCodeCount);

	if (reportFile == "")
	{
		writeln(reportFileContent);
	}
	else
	{
		mkdirRecurse(reportFile.dirName);
		toFile(reportFileContent, reportFile);
	}
}

private void removeStdinFile(const string[] fileNames)
{
	import std.file : exists, remove;

	if (fileNames.canFind("stdin") && exists(stdinFileName))
	{
		remove(stdinFileName);
	}
}

/// Reads `fileName`; standard input is saved as `stdinFileName`, which `fileName` becomes
private ubyte[] readSourceOrSkip(ref string fileName)
{
	if (fileName != "stdin")
	{
		return readFileOrSkip(fileName);
	}

	auto code = readStdin();
	fileName = stdinFileName;
	File f = File(fileName, "w");
	f.rawWrite(code);
	f.close();
	return code;
}

/// Reads a file, reporting on stderr and returning an empty array when it cannot be read
private ubyte[] readFileOrSkip(string fileName)
{
	import std.file : FileException;

	try
	{
		return readFile(fileName);
	}
	catch (FileException e)
	{
		stderr.writeln(e.msg);
		return [];
	}
}

/// Analyzes one parsed file, remembering what the checks that compare modules need from it
private MessageSet analyzeCollecting(string fileName, ASTCodegen.Module dmdModule, const StaticAnalysisConfig config,
	CloneCollector cloneCollector)
{
	return analyzeDmd(fileName, dmdModule, getModuleName(dmdModule.md), config, cloneCollector);
}

/// Lines of code as `--sloc` counts them: statements and declarations ending in `;` or `}`.
private ulong countLinesOfCode(string fileName, ubyte[] code)
{
	import dscanner.stats : isLineOfCode;

	LexerConfig lexerConfig;
	lexerConfig.fileName = fileName;
	lexerConfig.stringBehavior = StringBehavior.source;
	auto cache = StringCache(StringCache.defaultBucketCount);
	return getTokensForParser(code, lexerConfig, &cache).count!(token => isLineOfCode(token.type));
}

void generateSonarQubeGenericIssueDataReport(string[] fileNames, const StaticAnalysisConfig config,
	string reportFile = "")
{
	auto reporter = new SonarQubeGenericIssueDataReporter();
	auto cloneCollector = new CloneCollector;

	scope (exit)
		removeStdinFile(fileNames);

	foreach (fileName; fileNames)
	{
		auto code = readSourceOrSkip(fileName);

		// Skip files that could not be read and continue with the rest
		if (code.length == 0)
		{
			continue;
		}

		auto dmdModule = parseDmdModule(fileName, cast(string) code);
		MessageSet messageSet = analyzeCollecting(fileName, dmdModule, config, cloneCollector);
		reporter.addMessageSet(messageSet);
	}

	foreach (messageSet; cloneCollector.messageSets)
	{
		reporter.addMessageSet(messageSet);
	}

	string reportFileContent = reporter.getContent();

	if (reportFile == "")
	{
		writeln(reportFileContent);
	}
	else
	{
		mkdirRecurse(reportFile.dirName);
		toFile(reportFileContent, reportFile);
	}
}

/**
 * For multiple files
 *
 * Returns: true if there were errors or if there were warnings and `staticAnalyze` was true.
 */
bool analyze(string[] fileNames, const StaticAnalysisConfig config, string errorFormat)
{
	bool hasErrors;
	auto cloneCollector = new CloneCollector;
	scope (exit)
		removeStdinFile(fileNames);

	foreach (fileName; fileNames)
	{
		auto code = readSourceOrSkip(fileName);

		// Skip files that could not be read and continue with the rest
		if (code.length == 0)
		{
			continue;
		}

		auto dmdModule = parseDmdModule(fileName, cast(string) code);

		if (global.errors > 0 || global.warnings > 0)
		{
			hasErrors = true;
		}

		MessageSet results = analyzeCollecting(fileName, dmdModule, config, cloneCollector);

		if (results is null)
		{
			continue;
		}

		hasErrors = hasErrors || !results.empty;

		foreach (result; results[])
		{
			messageFunctionFormat(errorFormat, result, false, code);
		}
	}

	foreach (results; cloneCollector.messageSets)
	{
		hasErrors = true;

		foreach (result; results[])
		{
			messageFunctionFormat(errorFormat, result, false, readFile(result.fileName));
		}
	}

	return hasErrors;
}

/**
 * Interactive automatic issue fixing for multiple files
 *
 * Returns: true if there were parse errors.
 */
bool autofix(string[] fileNames, const StaticAnalysisConfig config, string errorFormat, bool autoApplySingle)
{
	import std.format : format;

	bool hasErrors;
	scope (exit)
		removeStdinFile(fileNames);

	foreach (fileName; fileNames)
	{
		auto code = readSourceOrSkip(fileName);

		// Skip files that could not be read and continue with the rest
		if (code.length == 0)
		{
			continue;
		}

		auto dmdModule = parseDmdModule(fileName, cast(string) code);

		if (global.errors > 0)
		{
			hasErrors = true;
		}

		MessageSet results = analyzeDmd(fileName, dmdModule, getModuleName(dmdModule.md), config);

		if (results is null)
		{
			continue;
		}

		AutoFix.CodeReplacement[][] fixes;
		size_t index;
		auto numAutofixes = results[].filter!(a => a.autofixes.length > (autoApplySingle ? 1 : 0)).count;

		foreach (result; results[])
		{
			if (autoApplySingle && result.autofixes.length == 1)
			{
				fixes ~= result.autofixes[0].expectReplacements.dup;
			}
			else if (result.autofixes.length)
			{
				index++;
				string fileProgress = format!"[%d / %d] "(index, numAutofixes);
				messageFunctionFormat(fileProgress ~ errorFormat, result, false, code);

				UserSelect selector;
				selector.addSpecial(-1, "Skip", "0", "n", "s");
				auto item = selector.show(result.autofixes.map!"a.name");

				switch (item)
				{
				case -1:
					break; // skip
				default:
					fixes ~= result.autofixes[item].expectReplacements.dup;
					break;
				}
			}
		}

		if (fixes.length == 0)
		{
			continue;
		}

		auto applicableFixes = fixes.withoutOverlaps;
		code = applyReplacements(code, applicableFixes.join);
		writeln("Writing changes to ", fileName);
		writeFileSafe(fileName, code);

		if (applicableFixes.length < fixes.length)
		{
			writefln("%s: %d fixes overlap another fix and were left out, run the fix again to apply them.",
				fileName, cast(ptrdiff_t) fixes.length - applicableFixes.length);
		}
	}

	return hasErrors;
}

private struct UserSelect
{
	import std.string : strip;

	struct SpecialAction
	{
		int id;
		string title;
		string[] shorthands;
	}

	SpecialAction[] specialActions;

	void addSpecial(int id, string title, string[] shorthands...)
	{
		specialActions ~= SpecialAction(id, title, shorthands.dup);
	}

	/// Returns an integer in the range 0 - regularItems.length or a
	/// SpecialAction id or -1 when EOF or empty.
	int show(R)(R regularItems)
	{
		// TODO: implement interactive preview
		// TODO: implement apply/skip all occurrences (per file or globally)
		foreach (special; specialActions)
		{
			writefln("%s) %s", special.shorthands[0], special.title);
		}

		size_t i;

		foreach (autofix; regularItems)
		{
			writefln("%d) %s", ++i, autofix);
		}

		while (true)
		{
			try
			{
				write(" > ");
				stdout.flush();
				string input = readln().strip;

				if (!input.length)
				{
					writeln();
					return -1;
				}

				foreach (special; specialActions)
				{
					if (special.shorthands.canFind(input))
					{
						return special.id;
				}
					}

				int item = input.to!int - 1;

				enforce(item >= 0 && item < regularItems.length, "Selected option number out of range.");

				return item;
			}
			catch (Exception e)
			{
				writeln("Invalid selection, try again. ", e.message);
			}
		}
	}
}

const(Module) parseModule(string fileName, ubyte[] code, RollbackAllocator* p,
		ref StringCache cache, ref const(Token)[] tokens,
		MessageDelegate dlgMessage, ulong* linesOfCode = null,
		uint* errorCount = null, uint* warningCount = null)
{
	import dscanner.stats : isLineOfCode;

	LexerConfig config;
	config.fileName = fileName;
	config.stringBehavior = StringBehavior.source;
	tokens = getTokensForParser(code, config, &cache);

	if (linesOfCode !is null)
	{
		(*linesOfCode) += count!(a => isLineOfCode(a.type))(tokens);
	}

	return dparse.parser.parseModule(tokens, fileName, p, dlgMessage, errorCount, warningCount);
}

const(Module) parseModule(string fileName, ubyte[] code, RollbackAllocator* p,
		string errorFormat, ref StringCache cache, bool report, ref const(Token)[] tokens,
		ulong* linesOfCode = null, uint* errorCount = null, uint* warningCount = null)
{
	auto writeMessages = delegate(string fileName, size_t line, size_t column, string message, bool isError){
		// TODO: proper index and column ranges
		return messageFunctionFormat(errorFormat,
			Message(Message.Diagnostic.from(fileName, [0, 0], line, [column, column], message), "dscanner.syntax"),
			isError, code);
	};

	return parseModule(fileName, code, p, cache, tokens,
		report ? toDelegate(&messageFunctionJSON) : writeMessages,
		linesOfCode, errorCount, warningCount);
}

version (unittest)
{
	shared static this()
	{
		// mute dsymbol warnings in tests
		static if (__VERSION__ >= 2_101)
		{
			import std.logger : sharedLog, LogLevel;
			(cast()sharedLog).logLevel = LogLevel.error;
		}
		else
		{
			import std.experimental.logger : globalLogLevel, LogLevel;
			globalLogLevel = LogLevel.error;
		}
	}
}

version (unittest)
{
	private string makeScratchDir(string testName)
	{
		import std.file : mkdirRecurse, tempDir;
		import std.path : buildPath;
		import std.uuid : randomUUID;

		auto dir = buildPath(tempDir, "dscanner_run_test_" ~ testName ~ "_" ~ randomUUID().toString());
		mkdirRecurse(dir);
		return dir;
	}

	private string writeScratchFile(string dir, string name, string content)
	{
		import std.file : write;
		import std.path : buildPath;

		auto path = buildPath(dir, name);
		write(path, content);
		return path;
	}

	private enum undocumentedSource = "module a;\nint value;\n";
	private enum cleanSource = "module clean;\n/// doc\nint value;\n";

	/// Runs `action` with `content` as the process standard input.
	version (Posix) private void withStdin(string content, scope void delegate() action)
	{
		import core.stdc.stdio : clearerr, cstdin = stdin;
		import core.sys.posix.unistd : close, dup, dup2;
		import std.file : write;
		import std.path : buildPath;

		auto dir = makeScratchDir("stdin");
		auto path = writeScratchFile(dir, "input.d", content);
		auto input = File(path, "r");
		auto savedDescriptor = dup(0);
		dup2(input.fileno, 0);
		clearerr(cstdin);
		scope (exit)
		{
			dup2(savedDescriptor, 0);
			close(savedDescriptor);
			clearerr(cstdin);
		}
		action();
	}

	private StaticAnalysisConfig enabledDuplicateConfig()
	{
		auto config = defaultStaticAnalysisConfig();
		config.duplicate_code_check = Check.enabled;
		return config;
	}
}

unittest
{
	import std.file : rmdirRecurse;

	auto dir = makeScratchDir("exit_status");
	scope (exit)
		rmdirRecurse(dir);
	auto warned = writeScratchFile(dir, "warned.d", undocumentedSource);
	auto clean = writeScratchFile(dir, "clean.d", cleanSource);

	assert(analyze([warned, clean], defaultStaticAnalysisConfig(), defaultErrorFormat),
		"a clean final file must not clear the warnings of an earlier file");
}

unittest
{
	import std.file : rmdirRecurse;

	auto dir = makeScratchDir("clean_exit_status");
	scope (exit)
		rmdirRecurse(dir);
	auto clean = writeScratchFile(dir, "clean.d", cleanSource);

	assert(!analyze([clean], defaultStaticAnalysisConfig(), defaultErrorFormat));
}

unittest
{
	import std.file : rmdirRecurse;

	auto dir = makeScratchDir("unreadable_analyze");
	scope (exit)
		rmdirRecurse(dir);
	auto unreadable = dir;
	auto warned = writeScratchFile(dir, "warned.d", undocumentedSource);

	assert(analyze([unreadable, warned], defaultStaticAnalysisConfig(), defaultErrorFormat),
		"an unreadable file is skipped and the remaining files are still analyzed");
}

unittest
{
	import std.file : readText, rmdirRecurse;
	import std.json : parseJSON;
	import std.path : buildPath;

	auto dir = makeScratchDir("unreadable_report");
	scope (exit)
		rmdirRecurse(dir);
	auto warned = writeScratchFile(dir, "warned.d", undocumentedSource);
	auto reportFile = buildPath(dir, "report.json");

	generateReport([dir, warned], defaultStaticAnalysisConfig(), reportFile);

	assert(parseJSON(readText(reportFile))["issues"].array.length > 0);
}

unittest
{
	import std.file : readText, rmdirRecurse;
	import std.json : parseJSON;
	import std.path : buildPath;

	auto dir = makeScratchDir("unreadable_sonar");
	scope (exit)
		rmdirRecurse(dir);
	auto warned = writeScratchFile(dir, "warned.d", undocumentedSource);
	auto reportFile = buildPath(dir, "report.json");

	generateSonarQubeGenericIssueDataReport([dir, warned], defaultStaticAnalysisConfig(), reportFile);

	assert(parseJSON(readText(reportFile))["issues"].array.length > 0);
}

version (unittest) version (Posix)
{
	private string[] issueLocations(string reportContent)
	{
		import std.json : JSONValue, parseJSON;

		string[] locations;

		foreach (issue; parseJSON(reportContent)["issues"].arrayNoRef)
		{
			JSONValue stripped = issue;
			stripped.object.remove("fileName");
			stripped.object.remove("primaryLocation");
			locations ~= stripped.toString();

			if (auto location = "primaryLocation" in issue.object)
			{
				locations ~= (*location)["textRange"].toString();
			}
		}

		return locations;
	}

	private string reportOf(string[] inputs, bool sonar, string stdinContent = null)
	{
		import std.file : readText, rmdirRecurse;
		import std.path : buildPath;

		auto dir = makeScratchDir("report");
		scope (exit)
			rmdirRecurse(dir);
		auto reportFile = buildPath(dir, "report.json");
		void run()
		{
			if (sonar)
			{
				generateSonarQubeGenericIssueDataReport(inputs, defaultStaticAnalysisConfig(), reportFile);
			}
			else
				generateReport(inputs, defaultStaticAnalysisConfig(), reportFile);
		}

		if (stdinContent is null)
		{
			run();
		}
		else
			withStdin(stdinContent, &run);

		return readText(reportFile);
	}

	unittest
	{
		import std.file : rmdirRecurse;

		auto dir = makeScratchDir("stdin_report");
		scope (exit)
			rmdirRecurse(dir);
		auto source = "module a;\nint f(int x) { return x; }\nint value;\n";
		auto file = writeScratchFile(dir, "a.d", source);

		assert(issueLocations(reportOf(["stdin"], false, source)) == issueLocations(reportOf([file], false)));
	}

	unittest
	{
		import std.file : rmdirRecurse;

		auto dir = makeScratchDir("stdin_sonar");
		scope (exit)
			rmdirRecurse(dir);
		auto source = "module a;\nint f(int x) { return x; }\nint value;\n";
		auto file = writeScratchFile(dir, "a.d", source);

		assert(issueLocations(reportOf(["stdin"], true, source)) == issueLocations(reportOf([file], true)));
	}
}
