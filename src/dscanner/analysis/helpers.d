// Copyright (c) 2014, Matthew Brennan Jones <matthew.brennan.jones@gmail.com>
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.helpers;

import std.exception : enforce;
import core.exception : AssertError;
import std.file : exists, remove;
import std.path : dirName;
import std.stdio;
import std.string;
import std.traits;

import dparse.ast;
import dparse.rollback_allocator;

import dscanner.analysis.base;
import dscanner.analysis.config;
import dscanner.analysis.run;
import dscanner.analysis.rundmd;
import dscanner.utils : getModuleName;
import dmd.astcodegen;
import dmd.frontend;

/// Extracts the text between two delimiters.
S between(S)(S value, S before, S after) if (isSomeString!S)
{
	return value.after(before).before(after);
}

/// Returns the prefix before the first separator.
S before(S)(S value, S separator) if (isSomeString!S)
{
	immutable i = indexOf(value, separator);

	if (i == -1)
	{
		return value;
	}

	return value[0 .. i];
}

/// Returns the suffix after the first separator.
S after(S)(S value, S separator) if (isSomeString!S)
{
	immutable i = indexOf(value, separator);

	if (i == -1)
	{
		return "";
	}

	return value[i + separator.length .. $];
}

/// EOL inside this project, for tests
private static immutable fileEol = q{
};

/// Identifies the assertion site for a failing analyzer fixture.
struct TestLocation
{
	/// Source file containing the assertion.
	string file;

	/// Source line containing the assertion.
	size_t line;
}

/// Checks the combined edits selected by `// fix:N` (zero-based) or `// fix` (the sole suggestion on that line).
void assertAutoFix(string before, string after, const StaticAnalysisConfig config,
	TestLocation origin = TestLocation(__FILE__, __LINE__))
{
	import std.algorithm : canFind, findSplit, sort;
	import std.conv : to;
	import std.typecons : tuple, Tuple;
	import dscanner.analysis.autofix : improveAutoFixWhitespace;

	const testFileName = writeTestSource(before);
	scope (exit) removeTestFile(testFileName);

	auto dmdModule = parseDmdModule(origin.file, before);
	auto rawWarnings = analyzeDmd(testFileName, dmdModule, getModuleName(dmdModule.md), config);

	Tuple!(Message, int)[] toApply;

	scope (failure)
	{
		if (toApply.length)
		{
			auto names = new string[toApply.length];

			foreach (index, pair; toApply)
			{
				names[index] = pair[0].autofixes[pair[1]].name;
			}

			stderr.writefln("Would have applied these fixes:%(\n- %s%)", names);
		}
		else
			stderr.writeln("Did not find any fixes at all up to this point.");

		import std.array : appender;

		auto lines = appender!(size_t[])();

		foreach (warning; rawWarnings[])
		{
			lines.put(warning.endLine == 0 ? 0 : warning.endLine - 1 + origin.line);
		}

		stderr.writeln("Found warnings on lines: ", lines.data);
	}

	int[] applyLines;
	applyLines.reserve(rawWarnings.length);
	toApply.reserve(rawWarnings.length);

	string[] codeLines = before.splitLines();

	foreach (rawWarning; rawWarnings[])
	{
		// Skip the warning if it is on line zero
		immutable size_t rawLine = rawWarning.endLine;

		if (rawLine == 0)
		{
			stderr.writefln("!!! Skipping warning because it is on line zero:\n%s", rawWarning.message);
			continue;
		}

		auto fixComment = codeLines[rawLine - 1].findSplit("// fix");

		if (!fixComment[1].length)
		{
			continue;
		}

		applyLines ~= cast(int)rawLine - 1;

		if (fixComment[2].startsWith(":"))
		{
			auto i = fixComment[2][1 .. $].to!int;
			assert(i >= 0, "can't use negative autofix indices");

			enforce(i < rawWarning.autofixes.length,
				new AssertError("autofix index out of range, diagnostic only has %s autofixes (%s)."
					.format(rawWarning.autofixes.length, fixNames(rawWarning)), origin.file, rawLine + origin.line));

			toApply ~= tuple(rawWarning, i);
			continue;
		}

		enforce(rawWarning.autofixes.length == 1,
			new AssertError("diagnostic has %s autofixes (%s), but expected exactly one."
				.format(rawWarning.autofixes.length, fixNames(rawWarning)), origin.file, rawLine + origin.line));

		toApply ~= tuple(rawWarning, 0);
	}

	foreach (i, codeLine; codeLines)
	{
		enforce(applyLines.canFind(i) || !codeLine.canFind("// fix"),
			new AssertError("Missing expected warning for autofix on line %s".format(i + origin.line),
				origin.file, i + origin.line));
	}

	AutoFix.CodeReplacement[] replacements;

	replacements.reserve(toApply.length);

	foreach_reverse (pair; toApply)
	{
		Message message = pair[0];
		AutoFix fix = message.autofixes[pair[1]];
		replacements ~= fix.expectReplacements;
	}

	replacements.sort!"a.range[0] < b.range[0]";

	improveAutoFixWhitespace(before, replacements);

	import dscanner.analysis.autofix : applySortedReplacements;

	const newCode = applySortedReplacements(before, replacements);

	if (newCode != after)
	{
		const onlyWhitespaceDiffers = newCode.replace("\t", "").replace(" ", "")
			== after.replace("\t", "").replace(" ", "").replace("\r", "");

		string formatDisplay(string code)
		{
			import std.array : appender;

			auto indented = appender!string();

			foreach (line; code.lineSplitter!(KeepTerminator.yes))
			{
				indented.put('\t');
				indented.put(line);
			}

			string ret = indented.data;

			if (onlyWhitespaceDiffers)
			{
				ret = ret
					.replace("\r", "\x1B[2m\\r\x1B[m")
					.replace("\t", "\x1B[2m→   \x1B[m")
					.replace(" ", "\x1B[2m⸱\x1B[m");
			}

			return ret;
		}

		throw new AssertError("Applying autofix didn't yield expected results. Expected:\n"
			~ formatDisplay(after)
			~ "\n\nActual:\n"
			~ formatDisplay(newCode),
			origin.file, origin.line);
	}
}

/// Removes a test fixture after verifying that it still exists.
package(dscanner) void removeTestFile(string fileName)
{
	assert(exists(fileName));
	remove(fileName);
}

/// Applies every warning's only fix at once, like `dscanner fix --applySingle`, and returns the result
string withSingleFixesApplied(string code, const StaticAnalysisConfig config)
{
	import dscanner.analysis.autofix : applyReplacements;
	import std.array : join;
	import std.file : write;
	import std.uuid : randomUUID;

	const fileName = "fixes_test_" ~ randomUUID.toString.replace("-", "_") ~ ".d";
	write(fileName, code);
	scope (exit)
		remove(fileName);

	auto parsed = parseDmdModule(fileName, code);
	import std.array : appender;

	auto changes = appender!(AutoFix.CodeReplacement[])();

	foreach (message; analyzeDmd(fileName, parsed, "test", config)[])
	{
		if (message.autofixes.length == 1)
		{
			changes.put(message.autofixes[0].expectReplacements);
		}
	}

	return cast(string) applyReplacements(cast(const(ubyte)[]) code, changes.data);
}

/// Files used to exercise a check in a project layout.
struct TestProject
{
	/// Relative path of the source under analysis.
	string fileName = "test.d";

	/// Contents of other files required by the fixture.
	const string[string] companions;
}

/// Checks reported messages and ranges against markers in the supplied source.
void assertAnalyzerWarningsDMD(string code, const StaticAnalysisConfig config,
	AnalysisPhase phase = AnalysisPhase.syntax, TestProject project = TestProject.init,
	TestLocation origin = TestLocation(__FILE__, __LINE__))
{
	import dmd.globals : global;
	import std.algorithm : sort;
	import std.file : chdir, getcwd, mkdirRecurse, rmdirRecurse, tempDir, write;
	import std.path : buildNormalizedPath, buildPath, dirName, isAbsolute, stripDrive;
	import std.uuid : randomUUID;

	// the analysed path may be virtual, so relative paths get the supplied code in a scratch working directory
	immutable scratchDir = buildPath(tempDir, "dscanner-test-" ~ randomUUID().toString());
	immutable previousDir = getcwd();
	mkdirRecurse(scratchDir);
	scope (exit)
	{
		chdir(previousDir);
		rmdirRecurse(scratchDir);
	}
	chdir(scratchDir);

	immutable analysedFileName = project.fileName.isAbsolute
		? project.fileName.stripDrive.chompPrefix("/")
		: project.fileName;

	const file = origin.file;
	const line = origin.line;

	if (analysedFileName.length)
	{
		enforce(!buildNormalizedPath(analysedFileName).startsWith(".."),
			new AssertError("Analysed path must stay inside the scratch directory: " ~ analysedFileName, file, line));

		mkdirRecurse(dirName(analysedFileName));
		write(analysedFileName, code);
	}

	foreach (companionName, companionCode; project.companions)
	{
		enforce(!buildNormalizedPath(companionName).startsWith("..") && !companionName.isAbsolute,
			new AssertError("Companion path must stay inside the scratch directory: " ~ companionName, file, line));

		mkdirRecurse(dirName(companionName));
		write(companionName, companionCode);
	}

	auto dmdModule = parseDmdModule(file, code);

	enforce(global.errors == 0,
		new AssertError("Failed to parse DMD module", file));

	if (phase == AnalysisPhase.semantic)
	{
		dmdModule.fullSemantic();
	}

	struct FoundWarning
	{
		string msg;
		size_t startColumn, endColumn;
	}

	FoundWarning[] matchingWarning(FoundWarning[] candidates, FoundWarning expected)
	{
		foreach (index, candidate; candidates)
		{
			const matchTextOnly = !expected.startColumn && !expected.endColumn;

			if (candidate.msg == expected.msg && (matchTextOnly || candidate == expected))
			{
				return candidates[index .. $];
			}
		}

		return null;
	}

	// Get the warnings grouped by line
	import std.array : Appender, appender;

	Appender!(FoundWarning[])[size_t] warnings;

	const rawWarnings = analyzeDmd(analysedFileName, dmdModule, getModuleName(dmdModule.md), config);

	foreach (rawWarning; rawWarnings[])
	{
		// Skip the warning if it is on line zero
		immutable size_t rawLine = rawWarning.endLine;

		if (rawLine == 0)
		{
			stderr.writefln("!!! Skipping warning because it is on line zero:\n%s",
					rawWarning.message);
			continue;
		}

		const warnLine = line - 1 + rawLine;
		warnings.require(warnLine).put(FoundWarning(
			format("[warn]: %s", rawWarning.message),
			rawWarning.startLine != rawWarning.endLine ? 1 : rawWarning.startColumn,
			rawWarning.endColumn,
		));
	}

	// Get all the messages from the comments in the code
	string[] codeLines = code.splitLines();
	size_t markedLine;
	Appender!(FoundWarning[])[size_t] messages;
	bool lastLineStartedComment, lastLineWasMarker;

	foreach (i, codeLine; codeLines)
	{
		// Get the line of this code line
		immutable isMarker = codeLine.stripLeft.startsWith("^") && (lastLineStartedComment || lastLineWasMarker);

		scope (exit)
		{
			lastLineStartedComment = codeLine.stripRight.endsWith("/+", "/*") > 0;
			lastLineWasMarker = isMarker;
		}

		const lineNo = i + line;

		if (isMarker)
		{
			auto start = codeLine.indexOf("^") + 1;
			assert(start != 0);
			auto end = codeLine.indexOfNeither("^", start) + 1;
			assert(end != 0);
			auto warn = codeLine.indexOf("[warn]:");
			assert(warn != -1, "malformed line, expected `[warn]: text` after `^^^^^` part");
			auto message = codeLine[warn .. $].stripRight;

			message = message.endsWith("+/", "*/") ? message[0 .. $ - 2].stripRight : message;
			markedLine = lastLineStartedComment ? lineNo - 1 : markedLine;

			messages.require(markedLine).put(FoundWarning(message, start, end));
			continue;
		}

		if (codeLine.indexOf("// [warn]:") == -1)
		{
			continue;
		}

		// Skip if there is no comment or code
		immutable string codePart = codeLine.before("// ");
		immutable string commentPart = codeLine.after("// ");

		if (!codePart.length || !commentPart.length)
		{
			continue;
		}

		// Get the message
		messages.require(lineNo).put(FoundWarning(commentPart));
	}

	// Throw an assert error if any messages are not listed in the warnings
	void matchMessages(size_t lineNo, FoundWarning[] lineMessages)
	{
		auto unmatched = warnings.get(lineNo, Appender!(FoundWarning[]).init).data.dup;

		foreach (message; lineMessages)
		{
			// No warning
			if (!unmatched.length)
			{
				immutable string errors = "Expected warning:\n%s\nFrom source code at (%s:?):\n%s".format(message,
						lineNo, codeLines[lineNo - line]);
				throw new AssertError(errors, file, lineNo);
			}

			auto sameMessage = matchingWarning(unmatched, FoundWarning(message.msg));

			// Different warning
			if (!sameMessage.length)
			{
				immutable string errors = "Expected warning:\n%s\nBut was:\n%s\nFrom source code at (%s:?):\n%s".format(
						message, unmatched[0], lineNo, codeLines[lineNo - line]);
				throw new AssertError(errors, file, lineNo);
			}

			// specified column range
			auto exact = matchingWarning(sameMessage, message);

			if (!exact.length)
			{
				import std.algorithm : max;
				import std.array : array;
				import std.range : repeat;
				import std.string : replace;

				auto actual = sameMessage[0];
				const missingRange = !actual.startColumn || actual.startColumn == actual.endColumn;
				const(char)[] actualRange = missingRange ? "no column range defined!"
					: ' '.repeat(max(0, cast(int)actual.startColumn - 1)).array
						~ '^'.repeat(max(0, cast(int)(actual.endColumn - actual.startColumn))).array;

				const(char)[] expectedRange = ' '.repeat(max(0, cast(int)message.startColumn - 1)).array
					~ '^'.repeat(max(0, cast(int)(message.endColumn - message.startColumn))).array;
				size_t paddingWidth = max(expectedRange.length, actualRange.length);
				immutable string errors = ("Wrong warning range: expected %s, but was %s\nFrom source "
					~ "code at (%s:?):\n%s\n%-*s <-- expected\n%-*s <-- actual").format(
						[message.startColumn, message.endColumn],
						[actual.startColumn, actual.endColumn],
						lineNo, codeLines[lineNo - line].replace("\t", " "),
						paddingWidth, expectedRange,
						paddingWidth, actualRange);
				throw new AssertError(errors, file, lineNo);
			}

			unmatched = removeFirstEqual(unmatched, exact[0]);
		}

		warnings[lineNo] = appender(unmatched);
	}

	foreach (lineNo, lineMessages; messages)
	{
		matchMessages(lineNo, lineMessages.data);
	}

	// Throw an assert error if there were any warnings that were not expected
	auto unexpectedWarnings = appender!(string[])();

	void recordUnexpected(size_t lineNo, FoundWarning[] found)
	{
		foreach (warning; found)
		{
			unexpectedWarnings.put("%s\nFrom source code at (%s:?):\n%s".format(warning,
				lineNo, codeLines[lineNo - line]));
		}
	}

	foreach (lineNo, lineWarnings; warnings)
	{
		recordUnexpected(lineNo, lineWarnings.data);
	}

	if (unexpectedWarnings.data.length)
	{
		immutable string message = "Unexpected warnings:\n" ~ unexpectedWarnings.data.join("\n");
		throw new AssertError(message, file, line);
	}
}

private T[] removeFirstEqual(T)(T[] items, T target)
{
	import std.algorithm : countUntil, remove;

	immutable index = items.countUntil(target);
	return index < 0 ? items : items.remove(index);
}

unittest
{
	import dscanner.analysis.config : Check, disabledConfig;

	StaticAnalysisConfig sac = disabledConfig();
	sac.vague_names_check = Check.enabled;
	sac.vague_names = "x,temp";

	assertAnalyzerWarningsDMD(q{
		void f() { int x, temp; } /+
		               ^ [warn]: Name `x` is vague; use a name that says what it holds.
		                  ^^^^ [warn]: Name `temp` is vague; use a name that says what it holds. +/
	}c, sac);
}

unittest
{
	import core.exception : AssertError;
	import dscanner.analysis.config : Check, disabledConfig;
	import std.exception : assertThrown;

	StaticAnalysisConfig sac = disabledConfig();
	sac.vague_names_check = Check.enabled;
	sac.vague_names = "x,temp";

	assertThrown!AssertError(assertAnalyzerWarningsDMD(q{
		void f() { int x, temp; } /+
		               ^ [warn]: Name `x` is vague; use a name that says what it holds. +/
	}c, sac));
}

unittest
{
	import dscanner.analysis.config : Check, disabledConfig;

	StaticAnalysisConfig sac = disabledConfig();
	sac.vague_names_check = Check.enabled;
	sac.vague_names = "data";

	assertAnalyzerWarningsDMD(q{
		module pkg.example;
		int data; /+
		    ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
	}c, sac, AnalysisPhase.syntax, TestProject("pkg/example.d"));
}

unittest
{
	assert(removeFirstEqual([1, 1], 1) == [1]);
	assert(removeFirstEqual([2, 1, 2], 2) == [1, 2]);
}

unittest
{
	import dscanner.analysis.config : Check, disabledConfig;
	import std.exception : assertThrown;
	import std.file : exists, mkdir, rmdirRecurse, tempDir;
	import std.conv : to;
	import std.process : thisProcessID;
	import std.path : buildPath;

	StaticAnalysisConfig sac = disabledConfig();
	sac.vague_names_check = Check.enabled;
	sac.vague_names = "data";

	const directory = "dscanner-escape-" ~ thisProcessID.to!string;
	const root = buildPath(tempDir, directory);
	mkdir(root);
	scope (exit)
		rmdirRecurse(root);

	const escapedPath = buildPath(root, "escape.d");
	assertThrown!AssertError(assertAnalyzerWarningsDMD("module escape; int count;", sac, AnalysisPhase.syntax,
		TestProject(buildPath("..", directory, "escape.d"))));
	assert(!exists(escapedPath));
}

unittest
{
	import dscanner.analysis.config : Check, disabledConfig;

	StaticAnalysisConfig sac = disabledConfig();
	sac.vague_names_check = Check.enabled;
	sac.vague_names = "data";

	assertAnalyzerWarningsDMD(q{
		module pkg.example;
		int data; /+
		    ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
	}c, sac, AnalysisPhase.syntax, TestProject("/virtual/pkg/example.d"));
}

version (unittest)
{
	/// Asserts the check warns exactly on `expectedLines`, for code whose first lines cannot carry `[warn]` markers.
	package void assertWarnedLines(string code, const StaticAnalysisConfig config, size_t[] expectedLines,
		string file = __FILE__, size_t line = __LINE__)
	{
		import dscanner.analysis.rundmd : analyzeDmd, parseDmdModule;
		import core.exception : AssertError;
		import std.array : array;
		import std.file : remove, write;
		import std.format : format;

		const fileName = writeTestSource(code);
		scope (exit)
			remove(fileName);

		auto parsed = parseDmdModule(fileName, code);
		import std.array : appender;

		auto warned = appender!(size_t[])();

		foreach (message; analyzeDmd(fileName, parsed, "test", config)[])
		{
			warned.put(message.startLine);
		}

		auto warnedLines = warned.data;

		enforce(warnedLines == expectedLines,
			new AssertError(format!"expected warnings on lines %s but got %s"(expectedLines, warnedLines),
				file, line));
	}

	package string makeScratchDir(string testName)
	{
		import std.file : mkdirRecurse, tempDir;
		import std.path : buildPath;
		import std.uuid : randomUUID;

		auto dir = buildPath(tempDir, "dscanner_run_test_" ~ testName ~ "_" ~ randomUUID().toString());
		mkdirRecurse(dir);
		return dir;
	}

	package size_t analyzerWarningCount(alias Analyzer)(string fileName, string code, TestCode testCode)
	{
		import std.file : write;

		write(fileName, code);
		scope (exit) remove(fileName);

		auto check = new Analyzer!ASTCodegen(fileName, testCode);
		parseDmdModule(fileName, code).accept(check);
		return check.messages.length;
	}
}

package string writeTestSource(string code)
{
	import std.file : write;

	enum path = "test.d";
	write(path, code);
	return path;
}
