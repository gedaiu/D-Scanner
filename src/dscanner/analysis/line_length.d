//          Copyright Brian Schott (Hackerpilot) 2015.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.line_length;

import dscanner.analysis.base;
import dscanner.analysis.source_range : FileTokens, lexFileTokens;
import core.stdc.string : strspn, strlen;
import dmd.tokens : Token, TOK;

/// Checks lines against `max_line_length`.
extern (C++) final class LineLengthCheck : BaseAnalyzerDmd
{
	mixin AnalyzerInfo!"long_line_check";
	private enum KEY = "dscanner.style.long_line";

	/// Diagnostic text including the configured limit.
	immutable string msg;

	/// Sets up the check for one source file with the requested unittest policy.
	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, int maxLineLength = 120)
	{
		import std.conv : to;

		super(fileName, testCode);
		msg = "Line is longer than " ~ to!string(maxLineLength) ~ " characters";

		auto measurement = LineMeasurement(lexFileTokens(fileName, FileTokens.all), maxLineLength,
			(uint line) => addErrorMessage(cast(ulong) line, 0uL, KEY, msg));
		measurement.checkFile();
	}

	private extern (D) static struct LineMeasurement
	{
		Token[] tokens;
		int maxLineLength;
		void delegate(uint) reportLine;
		uint currentLine = 1;
		int currentLineLen;

		void checkFile()
		{
			import std.conv : to;

			foreach (i, token; tokens)
			{
				switch (token.value)
				{
				case TOK.whitespace:
					switch (token.ptr[0])
					{
					case '\t':
						currentLineLen += 4;
						break;
					case '\r':
						break;
					case '\n', '\v':
						checkCurrentLineLength();
						break;
					default:
						currentLineLen += strspn(token.ptr, " ");
					}

					break;
				case TOK.comment:
					skipComment(tokenText(i));
					break;
				case TOK.string_:
					checkStringLiteral(tokenText(i));
					break;
				default:
					currentLineLen += token.toChars().strlen;
				}
			}
		}

		const(char)[] tokenText(size_t index)
		{
			import std.conv : to;

			const start = tokens[index].ptr;
			return index + 1 == tokens.length ? to!string(start) : start[0 .. tokens[index + 1].ptr - start];
		}

		void skipComment(const(char)[] commentStr)
		{
			import std.utf : byDchar;

			foreach (dchar c; commentStr.byDchar)
			{
				if (c == '\n' || c == '\v')
				{
					checkCurrentLineLength();
				}
			}
		}

		void checkStringLiteral(const(char)[] str)
		{
			import std.utf : byDchar;

			foreach (dchar c; str.byDchar)
			{
				if (c == '\t')
				{
					currentLineLen += 4;
				}
				else if (c == '\n' || c == '\v')
				{
					checkCurrentLineLength();
				}
				else if (c != '\r')
				{
					currentLineLen++;
				}
			}
		}

		void checkCurrentLineLength()
		{
			if (currentLineLen > maxLineLength)
			{
				reportLine(currentLine);
			}

			currentLine++;
			currentLineLen = 0;
		}
	}
}

@system unittest
{
	import dscanner.analysis.config : Check, StaticAnalysisConfig, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;
	import std.stdio : stderr;
	import std.array : replicate;
	import std.format : format;

	StaticAnalysisConfig sac = disabledConfig();
	sac.long_line_check = Check.enabled;

	assertAnalyzerWarningsDMD(q{
Window window = Platform.instance.createWindow("Дистанционное управление сварочным оборудованием			   ", null);
Window window = Platform.instance.createWindow("%s", null); // [warn]: Line is longer than 120 characters
unittest {
// with tabs
assert("foo" == "foooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooo1");
assert("foo" == "f%s2"); // [warn]: Line is longer than 120 characters
// with whitespace (don't overwrite)
    assert("foo" == "boooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooo3");
    assert("foo" == "b%s4"); // [warn]: Line is longer than 120 characters
}
	}c.format(
		"Дистанционное управление сварочным оборудованием\t\t\t\t",
		"o".replicate(99),
		"o".replicate(95),
	), sac);

	assertAnalyzerWarningsDMD(q{
	static assert("foo" == "booooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooo5");
    static assert("foo" == "b%s6"); // [warn]: Line is longer than 120 characters
	}c.format(
		"o".replicate(88),
	), sac);

	// reduced from std/regex/internal/thompson.d
	assertAnalyzerWarningsDMD(q{
			// whitespace on purpose, do not remove!
            mixin(`case IR.`~e~`:
                    opCacheTrue[pc] = &Ops!(true).op!(IR.`~e~`);
                    opCacheBackTrue[pc] = &BackOps!(true).op!(IR.`~e~`);
                `);
                                                                               mixin(`case IR.`~e~`:
                                                                            opCacheTrue[pc] = &Ops!(true).op!(IR.`~e~`);
                                                                            opCacheTrue[pc] = &Ops!(true).op!(IR.`~e~`);
%sopCacheBackTrue[pc] = &BackOps!(true).op!(IR.`~e~`); // [warn]: Line is longer than 120 characters
                `);
	}c.format(
		" ".replicate(69),
	), sac);

	// Test customizing max_line_length.
	sac.max_line_length = 115;
	assertAnalyzerWarningsDMD(q{
Window window = Platform.instance.createWindow("Дистанционное управлсварочным оборудованием			   ", null);
Window window = Platform.instance.createWindow("%s", null); // [warn]: Line is longer than 115 characters
unittest {
// with tabs
assert("foo" == "fooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooo1");
assert("foo" == "f%s2"); // [warn]: Line is longer than 115 characters
// with whitespace (don't overwrite)
    assert("foo" == "booooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooo3");
    assert("foo" == "b%s4"); // [warn]: Line is longer than 115 characters
}
	}c.format(
		"Дистанционное управлсварочным оборудованием\t\t\t\t",
		"o".replicate(94),
		"o".replicate(90),
	), sac);

	stderr.writeln("Unittest for LineLengthCheck passed.");
}
