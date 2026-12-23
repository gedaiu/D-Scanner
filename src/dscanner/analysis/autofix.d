module dscanner.analysis.autofix;

import std.algorithm : findSplit;
import std.conv : to;
import std.file : exists, remove;
import std.stdio;

import dscanner.analysis.base : AutoFix, Message;
import dscanner.analysis.config : StaticAnalysisConfig;
import dscanner.analysis.rundmd;
import dscanner.utils : getModuleName, readFile, readStdin, InputSource;

/// Lists the available edits for each diagnostic.
void listAutofixes(
	StaticAnalysisConfig config,
	string resolveMessage,
	InputSource inputSource,
	string inputFileName
)
{
	import std.format : format;
	import std.json : JSONValue;

	const isBytes = resolveMessage[0] == 'b';
	const bytes = isBytes ? resolveMessage[1 .. $].to!ulong : 0;
	const parts = resolveMessage.findSplit(":");
	const line = isBytes ? 0 : parts[0].to!uint;
	const column = isBytes ? 0 : parts[2].to!uint;

	bool matchesCursor(Message m)
	{
		return isBytes ? bytes >= m.startIndex && bytes <= m.endIndex
			: line >= m.startLine && line <= m.endLine
			&& (line > m.startLine || column >= m.startColumn)
			&& (line < m.endLine || column <= m.endColumn);
	}

	const fileName = inputSource == InputSource.standardInput ? "stdin.d" : inputFileName;
	ubyte[] code;

	if (inputSource == InputSource.standardInput)
	{
		code = readStdin();
		File f = File(fileName, "w");
		f.rawWrite(code);
		f.close();
	}
	else
	{
		code = readFile(fileName);
	}

	auto dmdModule = parseDmdModule(fileName, cast(string) code);
	auto moduleName = getModuleName(dmdModule.md);


	with (stdout.lockingTextWriter)
	{
		put("[");

		void writeReplacements(AutoFix autofix)
		{
			foreach (j, replacement; autofix.expectReplacements)
			{
				put(j == 0 ? "\n" : ",\n");
				put(format!"\t\t\t{\"range\": [%d, %d], \"newText\": %s}"(
					replacement.range[0],
					replacement.range[1],
					JSONValue(replacement.newText)));
			}
		}

		void writeFix(size_t i, AutoFix autofix)
		{
			put(i == 0 ? "\n" : ",\n");
			put("\t{\n");
			put(format!"\t\t\"name\": %s,\n"(JSONValue(autofix.name)));
			put("\t\t\"replacements\": [");

			writeReplacements(autofix);

			put("\n");
			put("\t\t]\n");
			put("\t}");
		}

		void writeFixes(Message message)
		{
			foreach (i, autofix; message.autofixes)
			{
				writeFix(i, autofix);
			}
		}

		foreach (message; analyzeDmd(fileName, dmdModule, moduleName, config)[])
		{
			if (matchesCursor(message))
			{
				writeFixes(message);
			}
		}

		put("\n]");
	}

	stdout.flush();

	if (inputSource == InputSource.standardInput)
	{
		assert(exists(fileName));
		remove(fileName);
	}
}

/// Keeps whole fixes in order, deferring any fix that overlaps an earlier one until the next run.
const(AutoFix.CodeReplacement)[][] withoutOverlaps(const(AutoFix.CodeReplacement[][]) fixes)
{
	KeptFixes kept;
	kept.fixes.reserve(fixes.length);

	foreach (fix; fixes)
	{
		kept.consider(fix);
	}

	return kept.fixes.data;
}

private struct KeptFixes
{
	import std.array : Appender;

	Appender!(const(AutoFix.CodeReplacement)[][]) fixes;

	void consider(const(AutoFix.CodeReplacement)[] fix)
	{
		foreach (change; fix)
		{
			if (overlapsEarlier(change))
			{
				return;
			}
		}

		fixes.put(fix);
	}

	bool overlapsEarlier(AutoFix.CodeReplacement change)
	{
		import std.algorithm : joiner;

		foreach (other; fixes.data.joiner)
		{
			if (change.range[0] < other.range[1] && other.range[0] < change.range[1])
			{
				return true;
			}
		}

		return false;
	}
}

/// Applies `changes` to `code` the way `dscanner fix` does: sorted, with whitespace cleaned up around them.
ubyte[] applyReplacements(const(ubyte)[] code, AutoFix.CodeReplacement[] changes)
{
	import std.algorithm : sort;

	// at the same start an insertion sorts first, so the removal after it is applied before it
	changes.sort!((a, b) => a.range[0] != b.range[0] ? a.range[0] < b.range[0] : a.range[1] < b.range[1]);
	improveAutoFixWhitespace(cast(const(char)[]) code, changes);
	ubyte[] result = code.dup;

	foreach_reverse (change; changes)
	{
		result = result[0 .. change.range[0]] ~ cast(const(ubyte)[]) change.newText ~ result[change.range[1] .. $];
	}

	return result;
}

package string applySortedReplacements(string source, const AutoFix.CodeReplacement[] replacements)
{
	auto code = source;

	foreach_reverse (change; replacements)
	{
		code = code[0 .. change.range[0]] ~ change.newText ~ code[change.range[1] .. $];
	}

	return code;
}

/// Adjusts edit boundaries to account for surrounding whitespace.
void improveAutoFixWhitespace(scope const(char)[] code, AutoFix.CodeReplacement[] replacements)
{
	import std.algorithm : endsWith, startsWith;
	import std.string : strip;
	import std.utf : stride, strideBack;

	enum WS
	{
		none, tab, space, newline
	}

	WS getWS(size_t i)
	{
		if (cast(ptrdiff_t) i < 0 || i >= code.length)
		{
			return WS.newline;
		}

		switch (code[i])
		{
			case '\n':
			case '\r':
				return WS.newline;
			case '\t':
				return WS.tab;
			case ' ':
				return WS.space;
			default:
				return WS.none;
		}
	}

	foreach (ref replacement; replacements)
	{
		assert(replacement.range[0] >= 0 && replacement.range[0] <= code.length
		&& replacement.range[1] >= 0 && replacement.range[1] <= code.length
		&& replacement.range[0] <= replacement.range[1],
			"trying to autofix whitespace on code that doesn't match with what the replacements were generated for");

		void growRight()
		{
			// this is basically: replacement.range[1]++;
			if (code[replacement.range[1] .. $].startsWith("\r\n"))
			{
				replacement.range[1] += 2;
			}
			else if (replacement.range[1] < code.length)
			{
				replacement.range[1] += code.stride(replacement.range[1]);
			}
		}

		void growLeft()
		{
			// this is basically: replacement.range[0]--;
			if (code[0 .. replacement.range[0]].endsWith("\r\n"))
			{
				replacement.range[0] -= 2;
			}
			else if (replacement.range[0] > 0)
			{
				replacement.range[0] -= code.strideBack(replacement.range[0]);
			}
		}

		void adjustInsertedText()
		{
			if (replacement.newText.startsWith(" ") && getWS(replacement.range[0] - 1))
			{
				replacement.newText = replacement.newText[1 .. $];
			}

			if (replacement.newText.startsWith("]", ")") && getWS(replacement.range[0] - 1) == WS.space)
			{
				growLeft();
			}

			if (replacement.newText.endsWith(" ") && getWS(replacement.range[1]))
			{
				replacement.newText = replacement.newText[0 .. $ - 1];
			}

			if (replacement.newText.endsWith("[", "(") && getWS(replacement.range[1]))
			{
				growRight();
			}
		}

		if (replacement.newText.strip.length)
		{
			adjustInsertedText();
			continue;
		}

		if (replacement.newText.length)
		{
			continue;
		}

		// Keep one separator when removal brings two whitespace characters together.
		switch (getWS(replacement.range[1]))
		{
			case WS.newline:
				switch (getWS(replacement.range[0] - 1))
				{
					case WS.newline:
					// Treat the start of the file like a newline, so removing its first line leaves no blank line.
						growRight();
						break;
					case WS.space:
					case WS.tab:
						growLeft();
						break;
					default:
						break;
				}

				break;
			case WS.space:
			case WS.tab:
				if (getWS(replacement.range[0] - 1))
				{
					growRight();
				}

				break;
			default:
				break;
		}
	}
}

unittest
{
	import std.algorithm : sort;

	AutoFix.CodeReplacement r(int start, int end, string s)
	{
		return AutoFix.CodeReplacement([start, end], s);
	}

	string test(string source, AutoFix.CodeReplacement[] replacements...)
	{
		auto code = source;
		replacements.sort!"a.range[0] < b.range[0]";
		improveAutoFixWhitespace(code, replacements);

		return applySortedReplacements(code, replacements);
	}

	assert(test("import a;\nimport b;", r(0, 9, "")) == "import b;");
	assert(test("import a;\r\nimport b;", r(0, 9, "")) == "import b;");
	assert(test("import a;\nimport b;", r(8, 9, "")) == "import a\nimport b;");
	assert(test("import a;\nimport b;", r(7, 8, "")) == "import ;\nimport b;");
	assert(test("import a;\r\nimport b;", r(7, 8, "")) == "import ;\r\nimport b;");
	assert(test("a b c", r(2, 3, "")) == "a c");
}

unittest
{
	const insertion = AutoFix.CodeReplacement([4, 4], "moved\n");
	const removal = AutoFix.CodeReplacement([4, 9], "");
	auto result = cast(string) applyReplacements(cast(const(ubyte)[]) "one\ngone\ntwo\n", [removal, insertion]);
	assert(result == "one\nmoved\ntwo\n", result);
}

/// An edit inside a range that an earlier fix moves away is dropped
unittest
{
	const move = [AutoFix.CodeReplacement([4, 9], ""), AutoFix.CodeReplacement([13, 13], "gone\n")];
	const editInsideMovedText = [AutoFix.CodeReplacement([6, 6], "{")];

	assert(withoutOverlaps([move, editInsideMovedText]) == [move]);
}

/// A fix with one overlapping replacement is dropped together with its other replacements
unittest
{
	const edit = [AutoFix.CodeReplacement([6, 8], "xx")];
	const move = [AutoFix.CodeReplacement([4, 9], ""), AutoFix.CodeReplacement([13, 13], "gone\n")];

	assert(withoutOverlaps([edit, move]) == [edit]);
}

/// Two fixes that replace the same range keep only the first
unittest
{
	const first = [AutoFix.CodeReplacement([4, 9], "one")];
	const second = [AutoFix.CodeReplacement([4, 9], "two")];

	assert(withoutOverlaps([first, second]) == [first]);
}

/// Fixes that only meet at a boundary are all kept
unittest
{
	const removal = [AutoFix.CodeReplacement([4, 9], "")];
	const insertionAtStart = [AutoFix.CodeReplacement([4, 4], "moved\n")];
	const insertionAtEnd = [AutoFix.CodeReplacement([9, 9], "after\n")];
	const sameInsertionPoint = [AutoFix.CodeReplacement([9, 9], "again\n")];
	auto fixes = [removal, insertionAtStart, insertionAtEnd, sameInsertionPoint];

	assert(withoutOverlaps(fixes) == fixes);
}
