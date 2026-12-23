module dscanner.analysis.commented_code;

import dscanner.analysis.base;
import dscanner.analysis.source_range : isWithin, lineStartOf, unittestExtents, Comments;
import dmd.tokens : TOK;

/// Checks for comments that contain D code
extern (C++) final class CommentedCodeCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"commented_code_check";

	enum string KEY = "dscanner.style.commented_code";
	enum string MESSAGE = "Comment contains code; delete it, version control remembers.";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.Module)
	{
		const skipped = testCode == TestCode.skip ? unittestExtents(source) : null;

		foreach (comment; CommentText().commentsIn(source))
		{
			if (CodeFragment.isCode(comment.text.data, source[lineStartOf(source, comment.start) .. comment.start])
				&& !skipped.isWithin(comment.start))
			{
				addErrorMessage([comment.start, comment.firstLineEnd], KEY, MESSAGE);
		}
			}
	}
}

private struct Comment
{
	import std.array : Appender;

	size_t start, end, firstLineEnd;
	Appender!string text;
	bool isLineRun;
}

private struct CommentText
{
	import std.array : Appender;

	Appender!(Comment[]) comments;

	Comment[] commentsIn(const(char)[] source)
	{
		import dscanner.analysis.source_range : tokensFrom;
		import dmd.tokens : TOK;
		import std.string : chomp, lineSplitter, startsWith;

		import std.array : appender;


		foreach (token; tokensFrom(source, 0, Comments.include))
		{
			if (token.value != TOK.comment)
			{
				continue;
			}

			const raw = source[token.start .. token.end].chomp;

			if (isDocumentation(raw))
			{
				continue;
			}

			const end = token.start + raw.length;
			const isRun = raw.startsWith("//") && isAloneOnLine(source, token.start);
			const continuesRun = isRun && comments.data.length && comments.data[$ - 1].isLineRun
				&& isOnNextLine(source[comments.data[$ - 1].end .. token.start]);

			if (continuesRun)
			{
				comments.data[$ - 1].text.put("\n");
				comments.data[$ - 1].text.put(contentOf(raw));
				comments.data[$ - 1].end = end;
				continue;
			}

			const firstLine = raw.lineSplitter.front;
			auto text = appender!string(contentOf(raw).idup);
			comments.put(Comment(token.start, end, token.start + firstLine.length, text, isRun));
		}

		return comments.data;
	}

	static bool isDocumentation(const(char)[] raw)
	{
		import std.string : startsWith;

		const isLineDoc = raw.startsWith("///") && (raw.length == 3 || raw[3] != '/');
		const isBlockDoc = raw.length > 4 && (startsWith(raw, "/**", "/++"));
		return isLineDoc || isBlockDoc;
	}

	static bool isAloneOnLine(const(char)[] source, size_t offset)
	{
		return isIndentation(source[lineStartOf(source, offset) .. offset]);
	}

	static bool isOnNextLine(const(char)[] gap)
	{
		import std.string : chompPrefix;

		return isIndentation(gap.chompPrefix("\r\n").chompPrefix("\n").chompPrefix("\r"));
	}

	static bool isIndentation(const(char)[] text)
	{
		import std.string : strip;

		return text.strip(" \t").length == 0;
	}

	static const(char)[] contentOf(const(char)[] raw)
	{
		import std.array : join;
		import std.string : chompPrefix, lineSplitter, startsWith, stripLeft;

		if (raw.startsWith("//"))
		{
			return raw[2 .. $];
		}

		const decoration = raw.startsWith("/+") ? "+" : "*";
		import std.array : appender;
		auto lines = appender!(const(char)[][])();

		foreach (line; raw[2 .. $ - 2].lineSplitter)
		{
			lines.put(line.stripLeft.chompPrefix(decoration));
		}

		return lines.data.join("\n");
	}
}

private struct CodeFragment
{
	static bool isCode(const(char)[] text, const(char)[] precedingCode)
	{
		return hasStatementOrBlockToken(text, precedingCode)
			&& (parsesWithoutErrors(text) || parsesWithoutErrors("void statements() {\n" ~ text ~ "\n}"));
	}

	static bool hasStatementOrBlockToken(const(char)[] text, const(char)[] precedingCode)
	{
		bool hasStatementToken;
		bool hasOtherToken;

		foreach (kind; tokenKindsOf(text))
		{
			hasStatementToken = hasStatementToken || kind == TOK.semicolon || kind == TOK.leftCurly;
			hasOtherToken = hasOtherToken || kind != TOK.semicolon;
		}

		return hasStatementToken && hasOtherToken && !isProse(text, precedingCode);
	}

	/// Lines such as `Note that;` read as prose, unless the first word is a type named just before the comment.
	static bool isProse(const(char)[] text, const(char)[] precedingCode)
	{
		import std.algorithm : canFind;
		import std.string : lineSplitter;

		foreach (line; text.lineSplitter)
		{
			if (!isTwoWordsAndSemicolon(line))
			{
				return false;
			}
		}

		const names = identifiersIn(text);
		return !names.length || !identifiersIn(precedingCode).canFind(names[0]);
	}

	static bool isTwoWordsAndSemicolon(const(char)[] line)
	{
		return tokenKindsOf(line) == [TOK.identifier, TOK.identifier, TOK.semicolon];
	}

	static TOK[] tokenKindsOf(const(char)[] text)
	{
		import dscanner.analysis.source_range : tokensFrom;

		const terminated = text ~ '\0';
		import std.array : appender;
		auto kinds = appender!(TOK[])();

		foreach (token; tokensFrom(terminated[0 .. $ - 1], 0))
		{
			kinds.put(token.value);
		}

		return kinds.data;
	}

	static string[] identifiersIn(const(char)[] text)
	{
		import dscanner.analysis.source_range : tokensFrom;

		const terminated = text ~ '\0';
		import std.array : appender;
		auto names = appender!(string[])();

		foreach (token; tokensFrom(terminated[0 .. $ - 1], 0))
		{
			if (token.value == TOK.identifier)
			{
				names.put(terminated[token.start .. token.end].idup);
			}
		}

		return names.data;
	}

	/// Parses `text` as a module, silencing the diagnostics: dmd reports them to the sink, never to the user.
	static bool parsesWithoutErrors(const(char)[] text)
	{
		import dmd.astcodegen : ASTCodegen;
		import dmd.errorsink : ErrorSinkLatch;
		import dmd.identifier : Identifier;
		import dmd.parse : Parser;

		const terminated = text ~ '\0';
		auto errors = new ErrorSinkLatch;
		auto module_ = new ASTCodegen.Module("commented.d", Identifier.idPool("commented"),
			doDocComment: false, doHdrGen: false);
		scope parser = new Parser!ASTCodegen(module_, terminated[0 .. $ - 1],
			doDocComment: false, errors, null, doUnittests: false);
		parser.nextToken();
		parser.parseModule();
		return !errors.sawErrors;
	}
}

version (unittest)
{
	import dscanner.analysis.config : Check, StaticAnalysisConfig, disabledConfig;

	private StaticAnalysisConfig enabledConfig()
	{
		auto config = disabledConfig();
		config.commented_code_check = Check.enabled;
		return config;
	}

	import dscanner.analysis.helpers : assertWarnedLines;
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		/* writeln(x); */ // [warn]: Comment contains code; delete it, version control remembers.

		/+ return 1; +/ // [warn]: Comment contains code; delete it, version control remembers.

		//int x = 1; // [warn]: Comment contains code; delete it, version control remembers.

		//import std.stdio; // [warn]: Comment contains code; delete it, version control remembers.

		void f()
		{
			//foo(); // [warn]: Comment contains code; delete it, version control remembers.
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		/* writeln(x); */ /+
		^^^^^^^^^^^^^^^^^ [warn]: Comment contains code; delete it, version control remembers. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		//void f() { // [warn]: Comment contains code; delete it, version control remembers.
		//	g();
		//}

		//if (a) { // [warn]: Comment contains code; delete it, version control remembers.
		//	foo();
		//} else {
		//	bar();
		//}
		void f() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		//int x = 1; // [warn]: Comment contains code; delete it, version control remembers.

		//int y = 2; // [warn]: Comment contains code; delete it, version control remembers.
	}c, sac);

	assertWarnedLines(q{
		void f()
		{
			// int x = 1;
			// foo(x);
		}
	}c, sac, [4]);

	assertWarnedLines(q{
		/*
		 * int x = 1;
		 */
	}c, sac, [2]);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		/// int x = 1;
		int a;

		/** int y = 2; */
		int b;

		/++ int z = 3; +/
		int c;

		/**
		 * int x = 1;
		 */
		void f() {}

		/**
		 * Example:
		 * ---
		 * int x = 1;
		 * foo(x);
		 * ---
		 */
		void g() {}

		/// foo();
		/// bar();
		void h() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		auto url = "// int x = 1;";
		auto block = "/* foo(); */";
		auto tokens = q{ int x; };
		enum text = `// return 1;`;
		char slash = '/';
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		// note: this is slow; fix later

		// TODO: fix this; it breaks on empty input

		// FIXME handle the {edge case} first

		// see https://dlang.org

		// foo

		// x = y + 1 roughly

		// the config {key: value} is read from disk; see docs

		// Wait; read this.

		// Boost Software License, Version 1.0; see LICENSE_1_0.txt

		// dscanner:disable style.commented_code

		// @suppress(dscanner.style.commented_code)

		// ========== section ==========

		//////////////////////////////
		void f() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		/*
		 * Copyright (c) 2024 The Authors. All rights reserved.
		 *
		 * Licensed under the Boost Software License, Version 1.0.
		 * See accompanying file LICENSE_1_0.txt or copy at
		 * https://www.boost.org/LICENSE_1_0.txt
		 */

		//   Copyright Somebody 2020 - 2024.
		// Distributed under the Boost Software License, Version 1.0.
		//    (See accompanying file LICENSE_1_0.txt or copy at
		//          https://www.boost.org/LICENSE_1_0.txt)
		void f() {}
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		//

		/**/

		/* */

		/++/

		// }

		// ;

		// ///// ;

		// {{{ ;

		// "unterminated string;

		// `unterminated;

		// 'x;

		// q{ ;

		// /+ ;

		// #include <stdio.h>;

		// 0x;

		// asm { ;

		// __gshared ; ] [

		// import ;

		// version (;

		// café, mañana; ñandú {

		// ÿ ; {

		// 日本語のコメント。 ;
		void f() {}
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	auto skipping = disabledConfig();
	skipping.commented_code_check = Check.skipTests;

	assertAnalyzerWarnings(q{
		unittest
		{
			// int old;
		}
	}c, skipping);

	assertAnalyzerWarnings(q{
		//int x = 1; // [warn]: Comment contains code; delete it, version control remembers.
		unittest {}
	}c, skipping);

	assertAnalyzerWarnings(q{
		// If needed;

		// Note that;
		void f() {}
	}c, enabledConfig());

	assertWarnedLines(q{
		version (unittest) enum testing = true;
		// int old;
		void f() {}
	}c, skipping, [3]);

	assertAnalyzerWarnings(q{
		// If needed;
		// Note that;
		int a;
	}c, enabledConfig());

	assertWarnedLines(q{
		struct Record {} // Record old;
	}c, enabledConfig(), [2]);

	assertWarnedLines(q{
		/+
		 + return 1;
		 +/
	}c, enabledConfig(), [2]);
}
