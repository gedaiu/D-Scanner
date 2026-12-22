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

S between(S)(S value, S before, S after) if (isSomeString!S)
{
	return value.after(before).before(after);
}

S before(S)(S value, S separator) if (isSomeString!S)
{
	immutable i = indexOf(value, separator);

	if (i == -1)
	{
		return value;
	}

	return value[0 .. i];
}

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

/**
 * This assert function will analyze the passed in code, get the warnings, and
 * apply all specified autofixes all at once.
 *
 * Indicate which autofix to apply by adding a line comment at the end of the
 * line with the following content: `// fix:0`, where 0 is the index which
 * autofix to apply. There may only be one diagnostic on a line with this fix
 * comment. Alternatively you can also just write `// fix` to apply the only
 * available suggestion.
 */
void assertAutoFix(string before, string after, const StaticAnalysisConfig config,
	string file = __FILE__, size_t line = __LINE__)
{
	import std.algorithm : canFind, findSplit, map, sort;
	import std.conv : to;
	import std.typecons : tuple, Tuple;
	import dscanner.analysis.autofix : improveAutoFixWhitespace;

	MessageSet rawWarnings;
	auto testFileName = "test.d";
	File f = File(testFileName, "w");
	scope(exit)
	{
		assert(exists(testFileName));
		remove(testFileName);
	}

	f.rawWrite(before);
	f.close();

	auto dmdModule = parseDmdModule(file, before);
	rawWarnings = analyzeDmd(testFileName, dmdModule, getModuleName(dmdModule.md), config);

	string[] codeLines = before.splitLines();
	Tuple!(Message, int)[] toApply;
	int[] applyLines;

	scope (failure)
	{
		if (toApply.length)
		{
			stderr.writefln("Would have applied these fixes:%(\n- %s%)",
				toApply.map!"a[0].autofixes[a[1]].name");
		}
		else
			stderr.writeln("Did not find any fixes at all up to this point.");

		stderr.writeln("Found warnings on lines: ", rawWarnings[].map!(a
			=> a.endLine == 0 ? 0 : a.endLine - 1 + line));
	}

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

		if (fixComment[1].length)
		{
			applyLines ~= cast(int)rawLine - 1;

			if (fixComment[2].startsWith(":"))
			{
				auto i = fixComment[2][1 .. $].to!int;
				assert(i >= 0, "can't use negative autofix indices");

				enforce(i < rawWarning.autofixes.length,
					new AssertError("autofix index out of range, diagnostic only has %s autofixes (%s)."
						.format(rawWarning.autofixes.length, rawWarning.autofixes.map!"a.name"), file, rawLine + line));

				toApply ~= tuple(rawWarning, i);
			}
			else
			{
				enforce(rawWarning.autofixes.length == 1,
					new AssertError("diagnostic has %s autofixes (%s), but expected exactly one."
						.format(rawWarning.autofixes.length, rawWarning.autofixes.map!"a.name"), file, rawLine + line));

				toApply ~= tuple(rawWarning, 0);
			}
		}
	}

	foreach (i, codeLine; codeLines)
	{
		enforce(applyLines.canFind(i) || !codeLine.canFind("// fix"),
			new AssertError("Missing expected warning for autofix on line %s".format(i + line), file, i + line));
	}

	AutoFix.CodeReplacement[] replacements;

	foreach_reverse (pair; toApply)
	{
		Message message = pair[0];
		AutoFix fix = message.autofixes[pair[1]];
		replacements ~= fix.expectReplacements;
	}

	replacements.sort!"a.range[0] < b.range[0]";

	improveAutoFixWhitespace(before, replacements);

	string newCode = before;

	foreach_reverse (replacement; replacements)
	{
		newCode = newCode[0 .. replacement.range[0]] ~ replacement.newText ~ newCode[replacement.range[1] .. $];
	}

	if (newCode != after)
	{
		bool onlyWhitespaceDiffers = newCode.replace("\t", "").replace(" ", "")
			== after.replace("\t", "").replace(" ", "").replace("\r", "");

		string formatDisplay(string code)
		{
			string ret = code.lineSplitter!(KeepTerminator.yes).map!(a => "\t" ~ a).join;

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
			file, line);
	}
}

/// Applies every warning's only fix at once, like `dscanner fix --applySingle`, and returns the result
string withSingleFixesApplied(string code, const StaticAnalysisConfig config)
{
	import dscanner.analysis.autofix : applyReplacements;
	import std.algorithm : filter, map;
	import std.array : join;
	import std.file : write;
	import std.uuid : randomUUID;

	const fileName = "fixes_test_" ~ randomUUID.toString.replace("-", "_") ~ ".d";
	write(fileName, code);
	scope (exit)
		remove(fileName);

	auto parsed = parseDmdModule(fileName, code);
	auto changes = analyzeDmd(fileName, parsed, "test", config)[]
		.filter!(message => message.autofixes.length == 1)
		.map!(message => message.autofixes[0].expectReplacements)
		.join;
	return cast(string) applyReplacements(cast(const(ubyte)[]) code, changes);
}

void assertAnalyzerWarningsDMD(string code, const StaticAnalysisConfig config, bool semantic = false,
		string file = __FILE__, size_t line = __LINE__)
{
	assertAnalyzerWarningsDMDAt("test.d", code, config, semantic, null, file, line);
}

/// `companionFiles` maps relative paths to contents written beside the analysed file, for checks that look at other modules
void assertAnalyzerWarningsDMDAt(string requestedFileName, string code, const StaticAnalysisConfig config,
		bool semantic = false, const string[string] companionFiles = null, string file = __FILE__, size_t line = __LINE__)
{
	import dmd.globals : global;
	import std.algorithm : find, sort;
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

	immutable analysedFileName = requestedFileName.isAbsolute
		? requestedFileName.stripDrive.chompPrefix("/")
		: requestedFileName;

	if (analysedFileName.length)
	{
		enforce(!buildNormalizedPath(analysedFileName).startsWith(".."),
			new AssertError("Analysed path must stay inside the scratch directory: " ~ analysedFileName, file, line));

		mkdirRecurse(dirName(analysedFileName));
		write(analysedFileName, code);
	}

	foreach (companionName, companionCode; companionFiles)
	{
		enforce(!buildNormalizedPath(companionName).startsWith("..") && !companionName.isAbsolute,
			new AssertError("Companion path must stay inside the scratch directory: " ~ companionName, file, line));

		mkdirRecurse(dirName(companionName));
		write(companionName, companionCode);
	}

	auto dmdModule = parseDmdModule(file, code);

	enforce(global.errors == 0,
		new AssertError("Failed to parse DMD module", file));

	if (semantic)
	{
		dmdModule.fullSemantic();
	}

	MessageSet rawWarnings = analyzeDmd(analysedFileName, dmdModule, getModuleName(dmdModule.md), config);

	string[] codeLines = code.splitLines();

	struct FoundWarning
	{
		string msg;
		size_t startColumn, endColumn;
	}

	// Get the warnings grouped by line
	FoundWarning[][size_t] warnings;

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

		size_t warnLine = line - 1 + rawLine;
		warnings[warnLine] ~= FoundWarning(
			format("[warn]: %s", rawWarning.message),
			rawWarning.startLine != rawWarning.endLine ? 1 : rawWarning.startColumn,
			rawWarning.endColumn,
		);
	}

	// Get all the messages from the comments in the code
	FoundWarning[][size_t] messages;
	bool lastLineStartedComment = false;
	bool lastLineWasMarker = false;
	size_t markedLine;

	foreach (i, codeLine; codeLines)
	{
		// Get the line of this code line
		size_t lineNo = i + line;
		immutable isMarker = codeLine.stripLeft.startsWith("^") && (lastLineStartedComment || lastLineWasMarker);

		scope (exit)
		{
			lastLineStartedComment = codeLine.stripRight.endsWith("/+", "/*") > 0;
			lastLineWasMarker = isMarker;
		}

		if (isMarker)
		{
			auto start = codeLine.indexOf("^") + 1;
			assert(start != 0);
			auto end = codeLine.indexOfNeither("^", start) + 1;
			assert(end != 0);
			auto warn = codeLine.indexOf("[warn]:");
			assert(warn != -1, "malformed line, expected `[warn]: text` after `^^^^^` part");
			auto message = codeLine[warn .. $].stripRight;

			if (message.endsWith("+/", "*/"))
			{
				message = message[0 .. $ - 2].stripRight;
			}

			if (lastLineStartedComment)
			{
				markedLine = lineNo - 1;
			}

			messages[markedLine] ~= FoundWarning(message, start, end);
		}
		// Skip if no [warn] comment
		else if (codeLine.indexOf("// [warn]:") != -1)
		{
			// Skip if there is no comment or code
			immutable string codePart = codeLine.before("// ");
			immutable string commentPart = codeLine.after("// ");

			if (!codePart.length || !commentPart.length)
			{
				continue;
			}

			// Get the message
			messages[lineNo] ~= FoundWarning(commentPart);
		}
	}

	// Throw an assert error if any messages are not listed in the warnings
	foreach (lineNo, lineMessages; messages)
	{
		auto unmatched = warnings.get(lineNo, null).dup;

		foreach (message; lineMessages)
		{
			// No warning
			if (!unmatched.length)
			{
				immutable string errors = "Expected warning:\n%s\nFrom source code at (%s:?):\n%s".format(message,
						lineNo, codeLines[lineNo - line]);
				throw new AssertError(errors, file, lineNo);
			}

			auto sameMessage = unmatched.find!(a => a.msg == message.msg);

			// Different warning
			if (!sameMessage.length)
			{
				immutable string errors = "Expected warning:\n%s\nBut was:\n%s\nFrom source code at (%s:?):\n%s".format(
						message, unmatched[0], lineNo, codeLines[lineNo - line]);
				throw new AssertError(errors, file, lineNo);
			}

			// specified column range
			immutable hasRange = message.startColumn || message.endColumn;
			auto exact = sameMessage.find!(a => !hasRange || a == message);

			if (!exact.length)
			{
				import std.algorithm : max;
				import std.array : array;
				import std.range : repeat;
				import std.string : replace;

				auto actual = sameMessage[0];
				const(char)[] expectedRange = ' '.repeat(max(0, cast(int)message.startColumn - 1)).array
					~ '^'.repeat(max(0, cast(int)(message.endColumn - message.startColumn))).array;
				const(char)[] actualRange;

				if (!actual.startColumn || actual.startColumn == actual.endColumn)
				{
					actualRange = "no column range defined!";
				}
				else
					actualRange = ' '.repeat(max(0, cast(int)actual.startColumn - 1)).array
						~ '^'.repeat(max(0, cast(int)(actual.endColumn - actual.startColumn))).array;

				size_t paddingWidth = max(expectedRange.length, actualRange.length);
				immutable string errors = "Wrong warning range: expected %s, but was %s\nFrom source code at (%s:?):\n%s\n%-*s <-- expected\n%-*s <-- actual".format(
						[message.startColumn, message.endColumn],
						[actual.startColumn, actual.endColumn],
						lineNo, codeLines[lineNo - line].replace("\t", " "),
						paddingWidth, expectedRange,
						paddingWidth, actualRange);
				throw new AssertError(errors, file, lineNo);
			}

			unmatched = removeFirstEqual(unmatched, exact[0]);
		}

		warnings[lineNo] = unmatched;
	}

	// Throw an assert error if there were any warnings that were not expected
	string[] unexpectedWarnings;

	foreach (lineNo, lineWarnings; warnings)
	{
		foreach (warning; lineWarnings)
		{
			unexpectedWarnings ~= "%s\nFrom source code at (%s:?):\n%s".format(warning,
					lineNo, codeLines[lineNo - line]);
	}
		}

	if (unexpectedWarnings.length)
	{
		immutable string message = "Unexpected warnings:\n" ~ unexpectedWarnings.join("\n");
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

	assertAnalyzerWarningsDMDAt("pkg/example.d", q{
		module pkg.example;
		int data; /+
		    ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
	}c, sac);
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
	assertThrown!AssertError(assertAnalyzerWarningsDMDAt(buildPath("..", directory, "escape.d"),
		"module escape; int count;", sac));
	assert(!exists(escapedPath));
}

unittest
{
	import dscanner.analysis.config : Check, disabledConfig;

	StaticAnalysisConfig sac = disabledConfig();
	sac.vague_names_check = Check.enabled;
	sac.vague_names = "data";

	assertAnalyzerWarningsDMDAt("/virtual/pkg/example.d", q{
		module pkg.example;
		int data; /+
		    ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
	}c, sac);
}
