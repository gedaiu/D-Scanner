// Distributed under the Boost Software License, Version 1.0.
//	  (See accompanying file LICENSE_1_0.txt or copy at
//			http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.allman;

import dscanner.analysis.base;
import dscanner.analysis.source_range : FileTokens, lexFileTokens;
import dmd.tokens : Token, TOK;

/// Checks that braces appear on their own lines.
extern (C++) final class AllManCheck : BaseAnalyzerDmd
{
	mixin AnalyzerInfo!"allman_braces_check";

	private enum string KEY = "dscanner.style.allman";
	private enum string MESSAGE = "Braces should be on their own line";

	/// Tokens used to locate opening braces and their preceding lines.
	Token[] tokens;

	/// Sets up the check for one source file with the requested unittest policy.
	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
		tokens = lexFileTokens(fileName, FileTokens.syntaxWithEnd);
		checkBraces();
	}

	private void checkBraces()
	{
		foreach (i; 1 .. cast(ptrdiff_t) tokens.length - 1)
		{
			const curLine = tokens[i].loc.linnum;
			const prevTokenLine = tokens[i - 1].loc.linnum;

			const brace = tokens[i].value;

			if (curLine != prevTokenLine || (brace != TOK.leftCurly && brace != TOK.rightCurly))
			{
				continue;
			}

			const previous = tokens[i - 1].value;
			const repeated = previous == brace && tokens[i - 2].loc.linnum != curLine;

			if (repeated || (brace == TOK.leftCurly && previous == TOK.assign))
			{
				continue;
			}

			const inlineBrace = brace == TOK.leftCurly ? curLine == tokens[i + 1].loc.linnum
				: hasOpeningBrace(tokens[0 .. i], curLine);

			if (!inlineBrace)
			{
				addErrorMessage([tokens[i].loc.fileOffset, tokens[i].loc.fileOffset + 1], KEY, MESSAGE);
			}
		}
	}
}

private bool hasOpeningBrace(Token[] tokens, uint line)
{
	foreach_reverse (token; tokens)
	{
		if (token.loc.linnum != line)
		{
			break;
		}

		if (token.value == TOK.leftCurly)
		{
			return true;
		}
	}

	return false;
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;
	import std.format : format;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.allman_braces_check = Check.enabled;

	// check common allman style violation
	assertAnalyzerWarningsDMD(q{
		void testAllman()
		{
			while (true) { /+
			             ^ [warn]: %s +/
				auto f = 1;
			}

			do { // [warn]: %s
				auto f = 1;
			} while (true);

			// inline braces are OK
			while (true) { auto f = 1; }

			if (true) { // [warn]: %s
				auto f = 1;
			}
			if (true)
			{
				auto f = 1; } // [warn]: %s
			if (true) { auto f = 1; }
			foreach (r; [1]) { // [warn]: %s
			}
			foreach (r; [1]) {	}
			foreach_reverse (r; [1]) { // [warn]: %s
			}
			foreach_reverse (r; [1]) {	}
			for (int i = 0; i < 10; i++) { // [warn]: %s
			}
			for (int i = 0; i < 10; i++) { }

			// nested check
			while (true) { // [warn]: %s
				while (true) { // [warn]: %s
					auto f = 1;
				}
			}
		}
	}c.format(
		AllManCheck.MESSAGE,
		AllManCheck.MESSAGE,
		AllManCheck.MESSAGE,
		AllManCheck.MESSAGE,
		AllManCheck.MESSAGE,
		AllManCheck.MESSAGE,
		AllManCheck.MESSAGE,
		AllManCheck.MESSAGE,
		AllManCheck.MESSAGE,
	), sac);

	// check struct initialization
	assertAnalyzerWarningsDMD(q{
unittest
{
	struct Foo { int a; }
	Foo foo = {
		a: 1;
	};
}
	}, sac);

	// allow duplicate braces
	assertAnalyzerWarningsDMD(q{
unittest
{{
}}
	}, sac);

	stderr.writeln("Unittest for Allman passed.");
}
