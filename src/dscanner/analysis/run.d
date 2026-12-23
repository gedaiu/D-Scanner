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
import std.path : buildPath, dirName;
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

/// Selects the output format for parser diagnostics.
enum DiagnosticOutput
{
	/// Write formatted diagnostics.
	text,
	/// Write JSON diagnostics.
	json
}

/// Selects how to handle a diagnostic with one fix.
enum SingleFix
{
	/// Prompt for a choice.
	prompt,
	/// Apply the single available fix.
	apply
}

/// Controls terminal coloring of diagnostic output.
private enum ColorOutput
{
	plain,
	ansi
}

/// Whether the next JSON diagnostic starts the output list.
bool first = true;

version (unittest)
	enum ut = true;
else
	enum ut = false;

/// Discards parser diagnostics when a caller requests silent parsing.
void doNothing(string, size_t, size_t, string, bool)
{
}

/// Default layout of text diagnostics.
immutable string defaultErrorFormat = "{filepath}({line}:{column})[{type}]: {message}";

/// Maps named output formats to their format strings.
string[string] errorFormatMap()
{
	static string[string] ret;

	if (ret is null)
	{
		ret = [
			"github": "::{type2} file={filepath},line={line},endLine={endLine},col={column},"
				~ "endColumn={endColumn},title={Type2} ({name})::{message}",
			"pretty": "\x1B[1m{filepath}({line}:{column}): {Type2}: \x1B[0m{message} "
				~ "\x1B[2m({name})\x1B[0m{context}{supplemental}",
			"digitalmars": "{filepath}({line},{column}): {Type2}: {message}",
		];
	}

	return ret;
}

/// Prints a diagnostic using the default layout.
void messageFunction(Message message, DiagnosticKind kind)
{
	messageFunctionFormat(defaultErrorFormat, message, kind);
}

/// Renders a diagnostic and its related locations with a format string.
void messageFunctionFormat(string format, Message message, DiagnosticKind kind, scope const(ubyte)[] code = null)
{
	const color = format.canFind("\x1B[") ? ColorOutput.ansi : ColorOutput.plain;

	if (color == ColorOutput.ansi)
	{
		version (Windows)
			enableColoredOutput();
	}

	struct DiagnosticType
	{
		string name;
		string colorCode;
	}

	string formatType(string pattern, DiagnosticType diagnosticType)
	{
		import std.ascii : toUpper;

		string upperFirst(string s) { return s[0].toUpper ~ s[1 .. $]; }
		string upper(string text)
		{
			auto result = text.dup;

			foreach (ref character; result)
			{
				character = toUpper(character);
			}

			return result.idup;
		}

		const type = diagnosticType.name;
		string type2 = type;

		if (type2 == "warn")
		{
			type2 = "warning";
		}

		const colorCode = diagnosticType.colorCode;
		auto s = pattern.replace("{type}", color == ColorOutput.ansi ? (colorCode ~ type ~ "\x1B[m") : type);
		s = s.replace("{Type}", color == ColorOutput.ansi ? (colorCode ~ upperFirst(type) ~ "\x1B[m")
			: upperFirst(type));
		s = s.replace("{TYPE}", color == ColorOutput.ansi ? (colorCode ~ upper(type) ~ "\x1B[m") : upper(type));
		s = s.replace("{type2}", color == ColorOutput.ansi ? (colorCode ~ type2 ~ "\x1B[m") : type2);
		s = s.replace("{Type2}", color == ColorOutput.ansi ? (colorCode ~ upperFirst(type2) ~ "\x1B[m")
			: upperFirst(type2));
		s = s.replace("{TYPE2}", color == ColorOutput.ansi ? (colorCode ~ upper(type2) ~ "\x1B[m") : upper(type2));

		return s;
	}

	auto s = DiagnosticFormat(message.diagnostic).formatBase(format, code, color);
	const diagnosticType = kind == DiagnosticKind.error
		? DiagnosticType("error", "\x1B[31m") : DiagnosticType("warn", "\x1B[33m");
	s = formatType(s, diagnosticType);
	s = s.replace("{name}", message.checkName);
	auto hints = appender!string();

	foreach (hint; message.supplemental)
	{
		hints.put("\n\t");
		hints.put(formatType(DiagnosticFormat(hint).formatBase(format, code, color), DiagnosticType("hint", "\x1B[35m"))
			.replace("{name}", "").replace("{supplemental}", "").replace("\n", "\n\t"));
	}

	s = s.replace("{supplemental}", hints.data);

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

private struct DiagnosticFormat
{
	Message.Diagnostic diagnostic;

	string formatBase(string format, scope const(ubyte)[] code, ColorOutput color)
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
		s = s.replace("{context}", formatContext(cast(const(char)[]) code, color));
		return s;
	}

	string formatContext(scope const(char)[] code, ColorOutput color)
	{
		import std.string : indexOf, lastIndexOf;

		const invalidOffsets = diagnostic.startIndex >= diagnostic.endIndex || diagnostic.endIndex > code.length;

		if (invalidOffsets || diagnostic.startColumn >= diagnostic.endColumn || diagnostic.startColumn == 0)
		{
			return null;
		}

		auto lineEnd = code.indexOf('\n', diagnostic.endIndex);

		if (lineEnd == -1)
		{
			lineEnd = code.length;
		}

		auto ret = appender!string;
		auto lineStart = code.lastIndexOf('\n', diagnostic.startIndex) + 1;
		ret.reserve((lineEnd - lineStart) + diagnostic.endColumn + (color == ColorOutput.ansi ? 30 : 10));
		ret ~= '\n';

		if (color == ColorOutput.ansi)
		{
			ret ~= "\x1B[m"; // reset
		}

		ret ~= code[lineStart .. lineEnd].replace('\t', ' ');
		ret ~= '\n';

		if (color == ColorOutput.ansi)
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

		if (color == ColorOutput.ansi)
		{
			ret ~= "\x1B[m"; // reset
		}

		return ret.data;
	}
}

/// Emits a syntax diagnostic as JSON.
void messageFunctionJSON(string fileName, size_t line, size_t column, string message, bool)
{
	writeJSON(Message(Message.Diagnostic.from(fileName, [0, 0], line, [column, column], message), "dscanner.syntax"));
}

/// Appends a diagnostic to the current JSON result list.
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

	void writeSupplemental()
	{
		if (!message.supplemental.length)
		{
			writeln(`      "supplemental": []`);
			return;
		}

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

		writeln();
		writeln(`      ]`);
	}

	writeSupplemental();

	write("    }");
}

/// Files and settings shared by one analysis run.
struct AnalysisInputs
{
	/// Source paths selected for analysis.
	string[] fileNames;

	/// Check settings applied to the input files.
	const StaticAnalysisConfig config;
}

/// Parses each input and reports syntax errors.
bool syntaxCheck(string[] fileNames, string errorFormat)
{
	StaticAnalysisConfig config = defaultStaticAnalysisConfig();
	return analyze(AnalysisInputs(fileNames, config), errorFormat);
}

/// Stands in for standard input on disk, so checks can read the source again later
private enum stdinFileName = "stdin.d";

/// Writes issue and source statistics in D-Scanner JSON format.
void generateReport(AnalysisInputs inputs, string reportFile = "")
{
	first = true;

	scope (exit)
		AnalysisInput.removeStdinFile(inputs.fileNames);

	auto reporter = new DScannerJsonReporter();
	auto statsCollector = new StatsCollector!ASTCodegen();
	auto cloneCollector = new CloneCollector;
	ulong lineOfCodeCount;

	foreach (fileName; inputs.fileNames)
	{
		auto code = AnalysisInput.readSourceOrSkip(fileName);

		// Skip files that could not be read and continue with the rest
		if (code.length == 0)
		{
			continue;
		}

		lineOfCodeCount += AnalysisInput.countLinesOfCode(fileName, code);
		auto dmdModule = parseDmdModule(fileName, cast(string) code);
		dmdModule.accept(statsCollector);
		MessageSet messageSet = analyzeCollecting(fileName, dmdModule, inputs.config, cloneCollector);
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

private struct AnalysisInput
{
	/// Reads `fileName`; standard input is saved as `stdinFileName`, which `fileName` becomes
	static ubyte[] readSourceOrSkip(ref string fileName)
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
	static ubyte[] readFileOrSkip(string fileName)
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

	static void removeStdinFile(const string[] fileNames)
	{
		import std.file : exists, remove;

		if (fileNames.canFind("stdin") && exists(stdinFileName))
		{
			remove(stdinFileName);
		}
	}

	/// Lines of code as `--sloc` counts them: statements and declarations ending in `;` or `}`.
	static ulong countLinesOfCode(string fileName, ubyte[] code)
	{
		import dscanner.stats : isLineOfCode;

		LexerConfig lexerConfig;
		lexerConfig.fileName = fileName;
		lexerConfig.stringBehavior = StringBehavior.source;
		auto cache = StringCache(StringCache.defaultBucketCount);
		return countLinesOfCode(getTokensForParser(code, lexerConfig, &cache));
	}

	static ulong countLinesOfCode(const(Token)[] tokens)
	{
		import dscanner.stats : isLineOfCode;

		ulong total;

		foreach (token; tokens)
		{
			total += isLineOfCode(token.type);
		}

		return total;
	}
}

/// Analyzes one parsed file, remembering what the checks that compare modules need from it
private MessageSet analyzeCollecting(string fileName, ASTCodegen.Module dmdModule, const StaticAnalysisConfig config,
	CloneCollector cloneCollector)
{
	return analyzeDmd(fileName, dmdModule, getModuleName(dmdModule.md), config, cloneCollector);
}

/// Writes issues in SonarQube generic issue format.
void generateSonarQubeGenericIssueDataReport(AnalysisInputs inputs,
	string reportFile = "")
{

	scope (exit)
		AnalysisInput.removeStdinFile(inputs.fileNames);

	auto cloneCollector = new CloneCollector;
	auto reporter = new SonarQubeGenericIssueDataReporter();

	foreach (fileName; inputs.fileNames)
	{
		auto code = AnalysisInput.readSourceOrSkip(fileName);

		// Skip files that could not be read and continue with the rest
		if (code.length == 0)
		{
			continue;
		}

		auto dmdModule = parseDmdModule(fileName, cast(string) code);
		MessageSet messageSet = analyzeCollecting(fileName, dmdModule, inputs.config, cloneCollector);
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

/// Returns: Whether any input produced a parse error or analysis warning.
bool analyze(AnalysisInputs inputs, string errorFormat)
{
	void printWarnings(string errorFormat, MessageSet results, const(ubyte)[] code = null)
	{
		foreach (result; results[])
		{
			messageFunctionFormat(errorFormat, result, DiagnosticKind.warning, code is null
				? readFile(result.fileName) : code);
		}
	}

	bool hasErrors;
	auto cloneCollector = new CloneCollector;
	scope (exit)
		AnalysisInput.removeStdinFile(inputs.fileNames);

	foreach (fileName; inputs.fileNames)
	{
		auto code = AnalysisInput.readSourceOrSkip(fileName);

		// Skip files that could not be read and continue with the rest
		if (code.length == 0)
		{
			continue;
		}

		auto dmdModule = parseDmdModule(fileName, cast(string) code);

		hasErrors = hasErrors || global.errors > 0 || global.warnings > 0;

		MessageSet results = analyzeCollecting(fileName, dmdModule, inputs.config, cloneCollector);

		if (results is null)
		{
			continue;
		}

		hasErrors = hasErrors || !results.empty;

		printWarnings(errorFormat, results, code);
	}

	foreach (results; cloneCollector.messageSets)
	{
		hasErrors = true;

		printWarnings(errorFormat, results);
	}

	return hasErrors;
}

/// Applies selected fixes across files and returns whether parsing failed.
bool autofix(AnalysisInputs inputs, string errorFormat, SingleFix singleFix)
{
	import std.format : format;

	scope (exit)
		AnalysisInput.removeStdinFile(inputs.fileNames);

	AutoFix.CodeReplacement[][] selectFixes(MessageSet results, ubyte[] code)
	{
		size_t numAutofixes;

		foreach (result; results[])
		{
			numAutofixes += result.autofixes.length > (singleFix == SingleFix.apply ? 1 : 0);
		}

		AutoFix.CodeReplacement[][] fixes;
		fixes.reserve(results.length);
		size_t index;

		foreach (result; results[])
		{
			if (result.autofixes.length == 0)
			{
				continue;
			}

			if (singleFix == SingleFix.apply && result.autofixes.length == 1)
			{
				fixes ~= result.autofixes[0].expectReplacements.dup;
				continue;
			}

			index++;
			const fileProgress = format!"[%d / %d] "(index, numAutofixes);
			messageFunctionFormat(fileProgress ~ errorFormat, result, DiagnosticKind.warning, code);

			UserSelect selector;
			selector.addSpecial(-1, "Skip", "0", "n", "s");
			const item = selector.show(fixNames(result));

			if (item != -1)
			{
				fixes ~= result.autofixes[item].expectReplacements.dup;
			}
		}

		return fixes;
	}

	bool hasErrors;

	foreach (fileName; inputs.fileNames)
	{
		auto code = AnalysisInput.readSourceOrSkip(fileName);

		// Skip files that could not be read and continue with the rest
		if (code.length == 0)
		{
			continue;
		}

		auto dmdModule = parseDmdModule(fileName, cast(string) code);

		hasErrors = hasErrors || global.errors > 0;

		MessageSet results = analyzeDmd(fileName, dmdModule, getModuleName(dmdModule.md), inputs.config);

		if (results is null)
		{
			continue;
		}

		auto fixes = selectFixes(results, code);

		if (fixes.length == 0)
		{
			continue;
		}

		auto applicableFixes = fixes.withoutOverlaps;
		code = applyReplacements(code, applicableFixes.join.dup);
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

package string[] fixNames(Message message)
{
	auto names = new string[message.autofixes.length];

	foreach (index, fix; message.autofixes)
	{
		names[index] = fix.name;
	}

	return names;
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

	private SpecialAction* specialAction(string input)
	{
		foreach (ref special; specialActions)
		{
			if (special.shorthands.canFind(input))
			{
				return &special;
			}
		}

		return null;
	}

	void addSpecial(int id, string title, string[] shorthands...)
	{
		specialActions ~= SpecialAction(id, title, shorthands.dup);
	}

	/// Returns a menu selection or special action, or -1 on empty input or EOF.
	int show(R)(R regularItems)
	{
		// TODO: Support preview and bulk apply/skip by file or across files.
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

				auto selected = specialAction(input);

				if (selected !is null)
				{
					return selected.id;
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

/// Parses source bytes using the supplied diagnostic handler.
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
		(*linesOfCode) += AnalysisInput.countLinesOfCode(tokens);
	}

	return dparse.parser.parseModule(tokens, fileName, p, dlgMessage, errorCount, warningCount);
}

/// Parses source bytes using the supplied diagnostic handler.
const(Module) parseModule(string fileName, ubyte[] code, RollbackAllocator* p,
		string errorFormat, ref StringCache cache, DiagnosticOutput output, ref const(Token)[] tokens,
		ulong* linesOfCode = null, uint* errorCount = null, uint* warningCount = null)
{
	const writeMessages = delegate(string fileName, size_t line, size_t column, string message, bool isError){
		// TODO: proper index and column ranges
		return messageFunctionFormat(errorFormat,
			Message(Message.Diagnostic.from(fileName, [0, 0], line, [column, column], message), "dscanner.syntax"),
			isError ? DiagnosticKind.error : DiagnosticKind.warning, code);
	};

	return parseModule(fileName, code, p, cache, tokens,
		output == DiagnosticOutput.json ? toDelegate(&messageFunctionJSON) : writeMessages,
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
	import dscanner.analysis.helpers : makeScratchDir;

	private string writeScratchFile(string path, string content)
	{
		import std.file : write;
		import std.path : buildPath;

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
		auto path = writeScratchFile(buildPath(dir, "input.d"), content);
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
	const warned = writeScratchFile(buildPath(dir, "warned.d"), undocumentedSource);
	const clean = writeScratchFile(buildPath(dir, "clean.d"), cleanSource);

	assert(analyze(AnalysisInputs([warned, clean], defaultStaticAnalysisConfig()), defaultErrorFormat),
		"a clean final file must not clear the warnings of an earlier file");
}

unittest
{
	import std.file : rmdirRecurse;

	auto dir = makeScratchDir("clean_exit_status");
	scope (exit)
		rmdirRecurse(dir);
	const clean = writeScratchFile(buildPath(dir, "clean.d"), cleanSource);

	assert(!analyze(AnalysisInputs([clean], defaultStaticAnalysisConfig()), defaultErrorFormat));
}

unittest
{
	import std.file : rmdirRecurse;

	auto dir = makeScratchDir("unreadable_analyze");
	scope (exit)
		rmdirRecurse(dir);
	const unreadable = dir;
	const warned = writeScratchFile(buildPath(dir, "warned.d"), undocumentedSource);

	assert(analyze(AnalysisInputs([unreadable, warned], defaultStaticAnalysisConfig()), defaultErrorFormat),
		"an unreadable file is skipped and the remaining files are still analyzed");
}

version (unittest)
private void assertReportSkipsUnreadableFile(string name, void function(AnalysisInputs, string) generate)
{
	import std.file : readText, rmdirRecurse;
	import std.json : parseJSON;
	import std.path : buildPath;

	auto dir = makeScratchDir(name);
	scope (exit)
		rmdirRecurse(dir);
	const warned = writeScratchFile(buildPath(dir, "warned.d"), undocumentedSource);
	auto reportFile = buildPath(dir, "report.json");

	generate(AnalysisInputs([dir, warned], defaultStaticAnalysisConfig()), reportFile);

	assert(parseJSON(readText(reportFile))["issues"].array.length > 0);
}

unittest
{
	assertReportSkipsUnreadableFile("unreadable_report", &generateReport);
}

unittest
{
	assertReportSkipsUnreadableFile("unreadable_sonar", &generateSonarQubeGenericIssueDataReport);
}

version (unittest) version (Posix)
{
	private string[] issueLocations(string reportContent)
	{
		import std.json : JSONValue, parseJSON;

		string[] locations;

		auto issues = parseJSON(reportContent)["issues"].array;
		locations.reserve(issues.length);

		foreach (issue; issues)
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

	private string reportOf(string[] inputs, void function(AnalysisInputs, string) generate, string stdinContent = null)
	{
		import std.file : readText, rmdirRecurse;
		import std.path : buildPath;

		auto dir = makeScratchDir("report");
		scope (exit)
			rmdirRecurse(dir);
		auto reportFile = buildPath(dir, "report.json");
		void run()
		{
			generate(AnalysisInputs(inputs, defaultStaticAnalysisConfig()), reportFile);
		}

		if (stdinContent is null)
		{
			run();
		}
		else
			withStdin(stdinContent, &run);

		return readText(reportFile);
	}

	private void assertStdinMatchesFile(string directoryName, void function(AnalysisInputs, string) generate)
	{
		import std.file : rmdirRecurse;

		auto dir = makeScratchDir(directoryName);
		scope (exit)
			rmdirRecurse(dir);
		auto source = "module a;\nint f(int x) { return x; }\nint value;\n";
		const file = writeScratchFile(buildPath(dir, "a.d"), source);

		assert(issueLocations(reportOf(["stdin"], generate, source)) == issueLocations(reportOf([file], generate)));
	}

	unittest
	{
		assertStdinMatchesFile("stdin_report", &generateReport);
	}

	unittest
	{
		assertStdinMatchesFile("stdin_sonar", &generateSonarQubeGenericIssueDataReport);
	}
}
