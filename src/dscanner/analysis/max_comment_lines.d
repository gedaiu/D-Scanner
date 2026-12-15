module dscanner.analysis.max_comment_lines;

import dscanner.analysis.base;
import dscanner.analysis.source_range : isWithin, lineStartOf, positionsOf, tokensFrom, unittestExtents;
import dmd.tokens : TOK;
import std.format : format;

/// Checks for non-documentation comments spanning more than a configurable number of lines
extern (C++) class MaxCommentLinesCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"max_comment_lines_check";

	enum string KEY = "dscanner.style.max_comment_lines";
	enum string MESSAGE = "Comment has %s lines; the maximum is %s.";

	immutable int maxLines;

	extern (D) this(string fileName, bool skipTests = false, int maxLines = 5)
	{
		super(fileName, skipTests);
		this.maxLines = maxLines;
	}

	override void visit(AST.Module mod)
	{
		const skipped = skipTests ? unittestExtents(source) : null;
		foreach (block; commentBlocks(source))
			if (block.lineCount > maxLines && !skipped.isWithin(block.firstLine[0]))
				addErrorMessage(block.firstLine, KEY, format!MESSAGE(block.lineCount, maxLines));
	}
}

private struct CommentBlock
{
	size_t[2] firstLine;
	size_t end;
	int lineCount;
	bool isOwnLine;
}

private CommentBlock[] commentBlocks(const(char)[] source)
{
	import std.algorithm.searching : startsWith;
	import std.string : lineSplitter, stripRight;

	CommentBlock[] blocks;
	bool isBeforeFirstToken = true;
	foreach (token; tokensFrom(source, 0, true))
	{
		if (token.value != TOK.comment)
			isBeforeFirstToken = false;
		if (token.value != TOK.comment || isBeforeFirstToken)
			continue;
		const text = source[token.start .. token.end].stripRight;
		if (isDocComment(text))
			continue;
		const end = token.start + text.length;
		const firstLineEnd = token.start + text.lineSplitter.front.length;
		const isOwnLine = startsLine(source, token.start);
		if (!text.startsWith("//"))
			blocks ~= CommentBlock([token.start, firstLineEnd], end, lineCountOf(text), false);
		else if (isOwnLine && blocks.length && blocks[$ - 1].isOwnLine
			&& isOnNextLine(source, blocks[$ - 1].end, token.start))
		{
			blocks[$ - 1].end = end;
			blocks[$ - 1].lineCount++;
		}
		else
			blocks ~= CommentBlock([token.start, end], end, 1, isOwnLine);
	}
	return blocks;
}

private bool isDocComment(const(char)[] text)
{
	import std.algorithm.searching : startsWith;

	return text.startsWith("///") || text.startsWith("/**") || text.startsWith("/++");
}

private int lineCountOf(const(char)[] text)
{
	import std.range : walkLength;
	import std.string : lineSplitter;

	return cast(int) text.lineSplitter.walkLength;
}

private bool startsLine(const(char)[] source, size_t offset)
{
	import std.algorithm.searching : all;
	import std.uni : isWhite;

	return source[lineStartOf(source, offset) .. offset].all!isWhite;
}

private bool isOnNextLine(const(char)[] source, size_t previousEnd, size_t offset)
{
	import std.algorithm : all;
	import std.uni : isWhite;

	const lines = positionsOf(source, [previousEnd, offset]).lines;
	return lines[1] - lines[0] == 1 && source[previousEnd .. offset].all!isWhite;
}

version (unittest)
{
	import dscanner.analysis.config : StaticAnalysisConfig;

	private void assertWarnedLines(string code, const StaticAnalysisConfig config, size_t[] expectedLines,
		string file = __FILE__, size_t line = __LINE__)
	{
		import dscanner.analysis.rundmd : analyzeDmd, parseDmdModule;
		import core.exception : AssertError;
		import std.algorithm : map;
		import std.array : array;
		import std.file : remove, write;
		import std.format : format;

		enum fileName = "test.d";
		write(fileName, code);
		scope (exit)
			remove(fileName);

		auto parsed = parseDmdModule(fileName, code);
		auto warnedLines = analyzeDmd("test.d", parsed, "test", config)[].map!(message => message.startLine).array;
		if (warnedLines != expectedLines)
			throw new AssertError(format!"expected warnings on lines %s but got %s"(expectedLines, warnedLines),
				file, line);
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.max_comment_lines_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test() {}
		// [warn]: Comment has 6 lines; the maximum is 5.
		// two
		// three
		// four
		// five
		// six
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		// one
		// two
		// three

		// four
		// five
		// six
	}c, sac);

	assertAnalyzerWarnings(q{
		int first; // one
		// two
		// three
		// four
		// five
		// six
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		/* one /+
		^^^^^^^^^ [warn]: Comment has 6 lines; the maximum is 5. +/
		   three
		   four
		   five
		   six */
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		/+ one /+
		^^^^^^^^^ [warn]: Comment has 6 lines; the maximum is 5. +/
		   three
		   four
		   five
		   six +/
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		/// one
		/// two
		/// three
		/// four
		/// five
		/// six
		/// seven
		void documented() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		/**
		 * one
		 * two
		 * three
		 * four
		 * five
		 * six
		 */
		void documented() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		/++
		 + one
		 + two
		 + three
		 + four
		 + five
		 + six
		 +/
		void documented() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		/* Copyright one
		   two
		   three
		   four
		   five
		   six */
		void test() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		// Copyright one
		// two
		// three
		// four
		// five
		// six
		void test() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		// one
		// two
		// three
		// four
		// five
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		/* one
		   two
		   three
		   four
		   five */
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		// one
		// two
		// three
		int interruption;
		// four
		// five
		// six
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int a; // one
			int b; // two
			int c; // three
			int d; // four
			int e; // five
			int f; // six
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto a = "// one";
			auto b = "// two";
			auto c = "// three";
			auto d = "// four";
			auto e = "// five";
			auto f = "// six";
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			// [warn]: Comment has 6 lines; the maximum is 5.
			// two
			// three
			// four
			// five
			// six
			call();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		//////// one
		//////// two
		//////// three
		//////// four
		//////// five
		//////// six
	}c, sac);

	StaticAnalysisConfig lenient = disabledConfig();
	lenient.max_comment_lines_check = Check.enabled;
	lenient.max_comment_lines = 10;

	assertAnalyzerWarnings(q{
		void test() {}
		// one
		// two
		// three
		// four
		// five
		// six
		// seven
		// eight
	}c, lenient);

	StaticAnalysisConfig strict = disabledConfig();
	strict.max_comment_lines_check = Check.enabled;
	strict.max_comment_lines = 2;

	assertAnalyzerWarnings(q{
		void test() {}
		// [warn]: Comment has 3 lines; the maximum is 2.
		// two
		// three
	}c, strict);

	strict.max_comment_lines = 1;

	assertWarnedLines("void test() {}\n// one\n// two\n", strict, [2]);
	assertWarnedLines("void test() {}\n// one\n\n// two\n", strict, []);

	strict.max_comment_lines = 0;

	assertAnalyzerWarnings(q{
		void test() {}
		// [warn]: Comment has 1 lines; the maximum is 0.
	}c, strict);


}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig skipping = disabledConfig();
	skipping.max_comment_lines_check = Check.skipTests;
	skipping.max_comment_lines = 1;

	assertAnalyzerWarnings(q{
		unittest
		{
			// one
			// two
		}
	}c, skipping);

	assertAnalyzerWarnings(q{
		void test() {}
		// [warn]: Comment has 2 lines; the maximum is 1.
		// two
		unittest {}
	}c, skipping);

	assertAnalyzerWarnings(q{
		void test() {}
		//// First sentence.
		//// Second sentence.
		void f() {}
	}c, skipping);

	StaticAnalysisConfig oneLine = skipping;
	oneLine.max_comment_lines = 0;

	assertAnalyzerWarnings(q{
		version (unittest) enum testing = true;
		// [warn]: Comment has 1 lines; the maximum is 0.
		void f() {}
	}c, oneLine);

	StaticAnalysisConfig twoLines = skipping;
	twoLines.max_comment_lines = 2;
	StaticAnalysisConfig noLines = skipping;
	noLines.max_comment_lines = 0;

	assertAnalyzerWarnings("module m;\r/* a /+\r^^^^^^^ [warn]: Comment has 4 lines; the maximum is 2. +/\rb\rc */\r",
		twoLines);

	assertAnalyzerWarnings("void f() {}\n\t// [warn]: Comment has 1 lines; the maximum is 0.\xE2\x80\xA8int n;\n",
		noLines);
}
