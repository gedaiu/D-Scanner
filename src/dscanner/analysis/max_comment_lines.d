module dscanner.analysis.max_comment_lines;

import std.exception : enforce;
import dscanner.analysis.base;
import dscanner.analysis.source_range : isWithin, lineStartOf, positionsOf, tokensFrom, unittestExtents;
import dmd.tokens : TOK;
import std.format : format;

/// The comment syntaxes D supports, each with its own line limit
enum CommentKind
{
	line,
	block,
	nesting,
	docLine,
	docBlock,
	docNesting,
}

/// Maximum number of lines per comment kind; a negative limit means unlimited
struct CommentLineLimits
{
	int[CommentKind.max + 1] byKind = [5, 5, 5, -1, -1, -1];

	int opIndex(CommentKind kind) const => byKind[kind];
}

/// Checks for comments spanning more lines than the limit configured for their kind
extern (C++) class MaxCommentLinesCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"max_comment_lines_check";

	enum string KEY = "dscanner.style.max_comment_lines";
	enum string MESSAGE = "Comment has %s lines; the maximum is %s.";

	immutable CommentLineLimits limits;

	extern (D) this(string fileName, bool skipTests = false, CommentLineLimits limits = CommentLineLimits.init)
	{
		super(fileName, skipTests);
		this.limits = limits;
	}

	override void visit(AST.Module mod)
	{
		import std.algorithm.iteration : filter;

		const skipped = skipTests ? unittestExtents(source) : null;
		auto tooLong = commentBlocks(source)
			.filter!(block => limits[block.kind] >= 0 && block.lineCount > limits[block.kind])
			.filter!(block => !skipped.isWithin(block.firstLine[0]));

		foreach (block; tooLong)
		{
			addErrorMessage(block.firstLine, KEY, format!MESSAGE(block.lineCount, limits[block.kind]));
		}
	}
}

private struct CommentBlock
{
	size_t[2] firstLine;
	size_t end;
	int lineCount;
	bool isOwnLine;
	CommentKind kind;
}

private CommentBlock[] commentBlocks(const(char)[] source)
{
	import std.string : lineSplitter, stripRight;

	CommentBlock[] blocks;
	bool isBeforeFirstToken = true;

	foreach (token; tokensFrom(source, 0, true))
	{
		if (token.value != TOK.comment)
		{
			isBeforeFirstToken = false;
		}

		if (token.value != TOK.comment || isBeforeFirstToken)
		{
			continue;
		}

		const text = source[token.start .. token.end].stripRight;
		const kind = kindOf(text);
		const end = token.start + text.length;
		const firstLineEnd = token.start + text.lineSplitter.front.length;
		const isOwnLine = startsLine(source, token.start);
		const isLineComment = kind == CommentKind.line || kind == CommentKind.docLine;

		if (!isLineComment)
		{
			blocks ~= CommentBlock([token.start, firstLineEnd], end, lineCountOf(text), false, kind);
		}
		else if (isOwnLine && blocks.length && blocks[$ - 1].isOwnLine && blocks[$ - 1].kind == kind
			&& isOnNextLine(source, blocks[$ - 1].end, token.start))
		{
			blocks[$ - 1].end = end;
			blocks[$ - 1].lineCount++;
		}
		else
			blocks ~= CommentBlock([token.start, end], end, 1, isOwnLine, kind);
	}

	return blocks;
}

private CommentKind kindOf(const(char)[] text)
{
	import std.algorithm.searching : startsWith;

	if (text.startsWith("///"))
	{
		return CommentKind.docLine;
	}

	if (text.startsWith("//"))
	{
		return CommentKind.line;
	}

	if (text.startsWith("/**") && text != "/**/")
	{
		return CommentKind.docBlock;
	}

	if (text.startsWith("/++") && text != "/++/")
	{
		return CommentKind.docNesting;
	}

	return text.startsWith("/*") ? CommentKind.block : CommentKind.nesting;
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

	private void limitPlainComments(ref StaticAnalysisConfig config, int maxLines)
	{
		config.max_line_comment_lines = maxLines;
		config.max_block_comment_lines = maxLines;
		config.max_nesting_comment_lines = maxLines;
	}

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

		enforce(warnedLines == expectedLines,
			new AssertError(format!"expected warnings on lines %s but got %s"(expectedLines, warnedLines),
				file, line));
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
	limitPlainComments(lenient, 10);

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
	limitPlainComments(strict, 2);

	assertAnalyzerWarnings(q{
		void test() {}
		// [warn]: Comment has 3 lines; the maximum is 2.
		// two
		// three
	}c, strict);

	limitPlainComments(strict, 1);

	assertWarnedLines("void test() {}\n// one\n// two\n", strict, [2]);
	assertWarnedLines("void test() {}\n// one\n\n// two\n", strict, []);

	limitPlainComments(strict, 0);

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
	limitPlainComments(skipping, 1);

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
	limitPlainComments(oneLine, 0);

	assertAnalyzerWarnings(q{
		version (unittest) enum testing = true;
		// [warn]: Comment has 1 lines; the maximum is 0.
		void f() {}
	}c, oneLine);

	StaticAnalysisConfig twoLines = skipping;
	limitPlainComments(twoLines, 2);
	StaticAnalysisConfig zeroLineLimit = skipping;
	limitPlainComments(zeroLineLimit, 0);

	assertAnalyzerWarnings("module m;\r/* a /+\r^^^^^^^ [warn]: Comment has 4 lines; the maximum is 2. +/\rb\rc */\r",
		twoLines);

	assertAnalyzerWarnings("void f() {}\n\t// [warn]: Comment has 1 lines; the maximum is 0.\xE2\x80\xA8int n;\n",
		zeroLineLimit);

	StaticAnalysisConfig docs = disabledConfig();
	docs.max_comment_lines_check = Check.enabled;
	docs.max_doc_line_comment_lines = 2;
	docs.max_doc_block_comment_lines = 2;
	docs.max_doc_nesting_comment_lines = 2;

	assertAnalyzerWarnings(q{
		void test() {}
		/// one
		/// two
		void documented() {}
		/** one
		    two */
		void blockDocumented() {}
		/++ one
		    two +/
		void nestingDocumented() {}
		/**/
		/++/
	}c, docs);

	assertAnalyzerWarnings(q{
		void test() {}
		/// one
		/// two
		// three
		// four
		// five
		void documented() {}
	}c, docs);

	assertAnalyzerWarnings(q{
		void test() {}
		/// [warn]: Comment has 3 lines; the maximum is 2.
		/// two
		/// three
		void documented() {}
	}c, docs);

	assertAnalyzerWarnings(q{
		void test() {}
		/** one /+
		^^^^^^^^^^ [warn]: Comment has 3 lines; the maximum is 2. +/
		    three */
		void documented() {}
	}c, docs);

	assertAnalyzerWarnings(q{
		void test() {}
		/++ one /+
		^^^^^^^^^^ [warn]: Comment has 3 lines; the maximum is 2. +/
		    three +/
		void documented() {}
	}c, docs);

	StaticAnalysisConfig separate = disabledConfig();
	separate.max_comment_lines_check = Check.enabled;
	separate.max_line_comment_lines = 1;
	separate.max_block_comment_lines = 3;
	separate.max_nesting_comment_lines = -1;

	assertAnalyzerWarnings(q{
		void test() {}
		/* one
		   two
		   three */
		/+ one
		   two
		   three
		   four
		   five
		   six +/
		// [warn]: Comment has 2 lines; the maximum is 1.
		// two
	}c, separate);
}
