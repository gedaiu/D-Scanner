module dscanner.analysis.commented_code;

import std.exception : enforce;
import dscanner.analysis.base;
import dscanner.analysis.source_range : isWithin, lineStartOf, unittestExtents;
import dmd.tokens : TOK;

/// Checks for comments that contain D code
extern (C++) class CommentedCodeCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"commented_code_check";

	enum string KEY = "dscanner.style.commented_code";
	enum string MESSAGE = "Comment contains code; delete it, version control remembers.";

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.Module)
	{
		const skipped = skipTests ? unittestExtents(source) : null;

		foreach (comment; commentsIn(source))
		{
			if (isCode(comment.text, source[lineStartOf(source, comment.start) .. comment.start]) && !skipped.isWithin(comment.start))
			{
				addErrorMessage([comment.start, comment.firstLineEnd], KEY, MESSAGE);
		}
			}
	}
}

private struct Comment
{
	size_t start, end, firstLineEnd;
	string text;
	bool isLineRun;
}

private Comment[] commentsIn(const(char)[] source)
{
	import dscanner.analysis.source_range : tokensFrom;
	import dmd.tokens : TOK;
	import std.algorithm : filter;
	import std.string : chomp, lineSplitter, startsWith;

	Comment[] comments;

	foreach (token; tokensFrom(source, 0, true).filter!(token => token.value == TOK.comment))
	{
		const raw = source[token.start .. token.end].chomp;

		if (isDocumentation(raw))
		{
			continue;
		}

		const end = token.start + raw.length;
		const isRun = raw.startsWith("//") && isAloneOnLine(source, token.start);
		const continuesRun = isRun && comments.length && comments[$ - 1].isLineRun
			&& isOnNextLine(source[comments[$ - 1].end .. token.start]);

		if (continuesRun)
		{
			comments[$ - 1].text ~= "\n" ~ contentOf(raw);
			comments[$ - 1].end = end;
			continue;
		}

		comments ~= Comment(token.start, end, token.start + raw.lineSplitter.front.length, contentOf(raw).idup, isRun);
	}

	return comments;
}

private bool isDocumentation(const(char)[] raw)
{
	import std.algorithm : any;
	import std.string : startsWith;

	const isLineDoc = raw.startsWith("///") && !raw.startsWith("////");
	const isBlockDoc = raw.length > 4 && ["/**", "/++"].any!(opening => raw.startsWith(opening));
	return isLineDoc || isBlockDoc;
}

private bool isAloneOnLine(const(char)[] source, size_t offset)
{
	return isIndentation(source[lineStartOf(source, offset) .. offset]);
}

private bool isOnNextLine(const(char)[] gap)
{
	import std.string : chompPrefix;

	return isIndentation(gap.chompPrefix("\r\n").chompPrefix("\n").chompPrefix("\r"));
}

private bool isIndentation(const(char)[] text)
{
	import std.algorithm : all;

	return text.all!(character => character == ' ' || character == '\t');
}

private const(char)[] contentOf(const(char)[] raw)
{
	import std.algorithm : map;
	import std.array : join;
	import std.string : chompPrefix, lineSplitter, startsWith, stripLeft;

	if (raw.startsWith("//"))
	{
		return raw[2 .. $];
	}

	const decoration = raw.startsWith("/+") ? "+" : "*";
	return raw[2 .. $ - 2].lineSplitter.map!(line => line.stripLeft.chompPrefix(decoration)).join("\n");
}

private bool isCode(const(char)[] text, const(char)[] precedingCode)
{
	return hasStatementOrBlockToken(text, precedingCode)
		&& (parsesWithoutErrors(text) || parsesWithoutErrors("void statements() {\n" ~ text ~ "\n}"));
}

private bool hasStatementOrBlockToken(const(char)[] text, const(char)[] precedingCode)
{
	import std.algorithm : any;

	const kinds = tokenKindsOf(text);
	return !isProse(text, precedingCode) && kinds.any!(kind => kind == TOK.semicolon || kind == TOK.leftCurly)
		&& kinds.any!(kind => kind != TOK.semicolon);
}

/// Lines such as `Note that;` read as prose, unless the first word is a type named just before the comment.
private bool isProse(const(char)[] text, const(char)[] precedingCode)
{
	import std.algorithm : all, any, canFind;
	import std.range : take;
	import std.string : lineSplitter;

	const namesPrecedingType = identifiersIn(text).take(1).any!(first => identifiersIn(precedingCode).canFind(first));
	return text.lineSplitter.all!isTwoWordsAndSemicolon && !namesPrecedingType;
}

private bool isTwoWordsAndSemicolon(const(char)[] line)
{
	return tokenKindsOf(line) == [TOK.identifier, TOK.identifier, TOK.semicolon];
}

private TOK[] tokenKindsOf(const(char)[] text)
{
	import dscanner.analysis.source_range : tokensFrom;
	import std.algorithm : map;
	import std.array : array;

	const terminated = text ~ '\0';
	return tokensFrom(terminated[0 .. $ - 1], 0).map!(token => token.value).array;
}

private string[] identifiersIn(const(char)[] text)
{
	import dscanner.analysis.source_range : tokensFrom;
	import std.algorithm : filter, map;
	import std.array : array;

	const terminated = text ~ '\0';
	return tokensFrom(terminated[0 .. $ - 1], 0)
		.filter!(token => token.value == TOK.identifier)
		.map!(token => terminated[token.start .. token.end].idup)
		.array;
}

/// Parses `text` as a module, silencing the diagnostics: dmd reports them to the sink, never to the user.
private bool parsesWithoutErrors(const(char)[] text)
{
	import dmd.astcodegen : ASTCodegen;
	import dmd.errorsink : ErrorSinkLatch;
	import dmd.identifier : Identifier;
	import dmd.parse : Parser;

	const terminated = text ~ '\0';
	auto errors = new ErrorSinkLatch;
	auto module_ = new ASTCodegen.Module("commented.d", Identifier.idPool("commented"), false, false);
	scope parser = new Parser!ASTCodegen(module_, terminated[0 .. $ - 1], false, errors, null, false);
	parser.nextToken();
	parser.parseModule();
	return !errors.sawErrors;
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

	/// Asserts the check warns exactly on `expectedLines`, for code whose first lines cannot carry `[warn]` markers.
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
		auto warnedLines = analyzeDmd(fileName, parsed, "test", config)[].map!(message => message.startLine).array;

		enforce(warnedLines == expectedLines,
			new AssertError(format!"expected warnings on lines %s but got %s"(expectedLines, warnedLines),
				file, line));
	}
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
