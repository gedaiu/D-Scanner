// Distributed under the Boost Software License, Version 1.0.
//	  (See accompanying file LICENSE_1_0.txt or copy at
//			http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.always_curly;

import dscanner.analysis.base;
import dscanner.analysis.source_range : statementEnd;

/// Reports control statement bodies that lack braces.
extern (C++) final class AlwaysCurlyCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"always_curly_check";

	private enum string KEY = "dscanner.style.always_curly";
	private enum string MESSAGE_POSTFIX = " must be follow by a BlockStatement aka. { }";

	///
	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, string braceStyle = "")
	{
		super(fileName, testCode);
		braces.isBraceOnOwnLine = braceStyle == "allman";
	}

	mixin visitBraceStatement!(AST.IfStatement, "if");
	mixin visitBraceStatement!(AST.ForStatement, "for");
	mixin visitBraceStatement!(AST.ForeachStatement, "foreach");
	mixin visitBraceStatement!(AST.ForeachRangeStatement, "foreach");
	mixin visitBraceStatement!(AST.WhileStatement, "while");
	mixin visitBraceStatement!(AST.DoStatement, "do");
	mixin visitBraceStatement!(AST.Catch, "catch") catchVisitor;

	private template visitBraceStatement(NodeType, string nodeName)
	{
		override void visit(NodeType node)
		{
			braces.withBraceContext(() => super.visit(node));

			static if (is(NodeType == AST.IfStatement))
				auto stmtBody = node.ifbody;
			else static if (is(NodeType == AST.Catch))
				auto stmtBody = node.handler;
			else
				auto stmtBody = node._body;

			if (!BraceReplacement.isBlock(stmtBody))
			{
				auto msg = nodeName ~ MESSAGE_POSTFIX;

				addErrorMessage(BraceReplacement(this).bodyRange(stmtBody), KEY, msg,
					[BraceReplacement(this).braceFix(stmtBody)]);
			}
		}
	}

	override void visit(AST.CompoundStatement cs)
	{
		if (braces.inCurlyStatement)
		{
			braces.hasCurlyBraces = true;
		}

		super.visit(cs);
	}

	override void visit(AST.TryCatchStatement tryCatchStatement)
	{
		BraceDiagnostic(this).visitTryBody(tryCatchStatement._body);

		foreach (catchStatement; *tryCatchStatement.catches)
		{
			catchVisitor.visit(catchStatement);
		}
	}

	override void visit(AST.TryFinallyStatement tryFinallyStatement)
	{
		auto oldHasCurlyBraces = braces.hasCurlyBraces;
		scope (success) braces.hasCurlyBraces = oldHasCurlyBraces;
		auto oldInCurlyStatement = braces.inCurlyStatement;
		scope (success) braces.inCurlyStatement = oldInCurlyStatement;

		if (tryFinallyStatement._body.isTryCatchStatement())
		{
			tryFinallyStatement._body.accept(this);
		}
		else
		{
			BraceDiagnostic(this).visitTryBody(tryFinallyStatement._body);
		}

		braces.hasCurlyBraces = false;
		braces.inCurlyStatement = true;
		BraceDiagnostic(this).checkStatement(tryFinallyStatement.finalbody, "finally");
	}

	private extern (D) static struct BraceContext
	{
		bool hasCurlyBraces;
		bool inCurlyStatement;
		bool isBraceOnOwnLine;

		void withBraceContext(scope void delegate() visitBody)
		{
			auto oldHasCurlyBraces = hasCurlyBraces;
			scope (success) hasCurlyBraces = oldHasCurlyBraces;
			auto oldInCurlyStatement = inCurlyStatement;
			scope (success) inCurlyStatement = oldInCurlyStatement;

			hasCurlyBraces = false;
			inCurlyStatement = true;
			visitBody();
		}
	}

	BraceContext braces;

	private extern (D) static struct BraceReplacement
	{
		AlwaysCurlyCheck analyzer;

		/// True when the statement is a `{ }` block, ignoring braces nested inside it such as lambda bodies
		static bool isBlock(AST.Statement statement)
		{
			return statement.isScopeStatement() !is null || statement.isCompoundStatement() !is null;
		}

		/// Wraps the statement in braces on their own lines, one indent level deeper than its owner
		AutoFix braceFix(AST.Statement statement)
		{
			import dscanner.analysis.source_range : indentAt, indentUnit, lineEndingOf;
			import std.ascii : isWhite;

			const start = statement.loc.fileOffset;
			size_t gapStart = start;

			while (gapStart > 0 && isWhite(analyzer.source[gapStart - 1]))
			{
				gapStart--;
			}

			const indent = indentAt(analyzer.source, gapStart);
			const lineEnding = lineEndingOf(analyzer.source);
			const braceLead = analyzer.braces.isBraceOnOwnLine ? lineEnding ~ indent : " ";
			const opening = (braceLead ~ "{" ~ lineEnding ~ indent ~ indentUnit(analyzer.source, indent)).idup;
			const closing = (lineEnding ~ indent ~ "}").idup;
			return AutoFix.replacement(gapStart, start, opening, "Wrap in braces")
				.concat(AutoFix.insertionAt(afterTrailingComment(statementEnd(analyzer.source, statement)), closing));
		}

		/// Offset past a `//` comment that follows on the same line, so the comment stays with its statement
		size_t afterTrailingComment(size_t offset)
		{
			import std.algorithm : startsWith;
			import std.string : indexOfAny;

			import dscanner.analysis.source_range : skipIndentation;

			const commentStart = skipIndentation(analyzer.source, offset);

			if (!analyzer.source[commentStart .. $].startsWith("//"))
			{
				return offset;
			}

			const lineLength = analyzer.source[commentStart .. $].indexOfAny("\r\n");
			return lineLength < 0 ? analyzer.source.length : commentStart + lineLength;
		}

		/// Range of a statement written without braces, up to its `;`.
		size_t[2] bodyRange(AST.Statement statement)
		{
			import dscanner.analysis.source_range : findToken;
			import dmd.tokens : TOK;

			return [statement.loc.fileOffset, findToken(analyzer.source, statement.loc.fileOffset, TOK.semicolon).end];
		}
	}

	private extern (D) static struct BraceDiagnostic
	{
		AlwaysCurlyCheck analyzer;

		void checkStatement(AST.Statement statement, string statementName)
		{
			statement.accept(analyzer);

			if (!analyzer.braces.hasCurlyBraces)
			{
				auto msg = statementName ~ MESSAGE_POSTFIX;
				analyzer.addErrorMessage(BraceReplacement(analyzer).bodyRange(statement),
					KEY, msg, [BraceReplacement(analyzer).braceFix(statement)]);
			}
		}

		void visitTryBody(AST.Statement body_)
		{
			analyzer.braces.withBraceContext(() => checkStatement(body_, "try"));
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.always_curly_check = Check.enabled;
	assertAnalyzerWarningsDMD(q{
		void testIf()
		{
			if (true)
			{
				return;
			}

			if (true) return; // [warn]: if must be follow by a BlockStatement aka. { }
		}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		void testIf()
		{
			if(true) return; /+
			         ^^^^^^^ [warn]: if must be follow by a BlockStatement aka. { } +/
		}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		void testFor()
		{
			for (int i = 0; i < 10; ++i)
			{
				return;
			}

			for (int i = 0; i < 10; ++i) return; // [warn]: for must be follow by a BlockStatement aka. { }
		}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		void testForEach()
		{
			foreach (it; 0 .. 10)
			{
				return;
			}

			foreach (it; 0 .. 10) return; // [warn]: foreach must be follow by a BlockStatement aka. { }
		}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		void testWhile()
		{
			while (true)
			{
				return;
			}

			while (true) return; // [warn]: while must be follow by a BlockStatement aka. { }
		}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		void testDoWhile()
		{
			do
			{
				return;
			} while (true);

			do return; while (true); return; // [warn]: do must be follow by a BlockStatement aka. { }
		}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		void testTryCatchFinally()
		{
			try
			{
				return;
			}
			catch (Exception e)
			{
				return;
			}
			finally
			{
				return;
			}

			try return; // [warn]: try must be follow by a BlockStatement aka. { }
			catch (Exception e) return; // [warn]: catch must be follow by a BlockStatement aka. { }
			finally return; // [warn]: finally must be follow by a BlockStatement aka. { }
		}
	}c, sac);

	stderr.writeln("Unittest for AutoFix AlwaysCurly passed.");
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, assertAutoFix;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.always_curly_check = Check.enabled;

	assertAutoFix(q{
		void test() {
			if(true) return; // fix:0
		}
	}c, q{
		void test() {
			if(true) {
				return; // fix:0
			}
		}
	}c, sac);

	assertAutoFix(q{
		void test() {
			foreach(_; 0 .. 10 ) return; // fix:0
		}
	}c, q{
		void test() {
			foreach(_; 0 .. 10 ) {
				return; // fix:0
			}
		}
	}c, sac);

	assertAutoFix(q{
		void test() {
			for(int i = 0; i < 10; ++i) return; // fix:0
		}
	}c, q{
		void test() {
			for(int i = 0; i < 10; ++i) {
				return; // fix:0
			}
		}
	}c, sac);

	assertAutoFix(q{
		void test() {
			do return; while(true); // fix:0
		}
	}c, q{
		void test() {
			do {
				return;
			} while(true); // fix:0
		}
	}c, sac);

	assertAutoFix(q{
		void test() {
			if(true)
				run(() { return; }); // fix:0
		}
	}c, q{
		void test() {
			if(true) {
				run(() { return; }); // fix:0
			}
		}
	}c, sac);

	assertAutoFix(q{
		void test() {
			foreach (x; xs) if (x > 1) { a(); } // fix:0
			b();
		}
	}c, q{
		void test() {
			foreach (x; xs) {
				if (x > 1) { a(); } // fix:0
			}
			b();
		}
	}c, sac);

	assertAutoFix(q{
		void test() {
			if (c) if (d) e(); else g(); // fix:0
		}
	}c, q{
		void test() {
			if (c) {
				if (d) {
				e();
			} else g(); // fix:0
			}
		}
	}c, sac);

	assertAutoFix("void test() {\n  if (true) return; // fix:0\n}\n",
		"void test() {\n  if (true) {\n    return; // fix:0\n  }\n}\n", sac);

	stderr.writeln("Unittest for AutoFix AlwaysCurly passed.");
}

/// The braces close after a `static if`, a `version` with an `else`, and a `do` loop used as a body
unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAutoFix;

	StaticAnalysisConfig sac = disabledConfig();
	sac.always_curly_check = Check.enabled;

	assertAutoFix(q{
		void test(int count) {
			foreach (i; 0 .. count)
				static if (is(typeof(i) == int)) {
					count++; // fix:0
				}
			count--;
		}
	}c, q{
		void test(int count) {
			foreach (i; 0 .. count) {
				static if (is(typeof(i) == int)) {
					count++; // fix:0
				}
			}
			count--;
		}
	}c, sac);

	assertAutoFix(q{
		void test(int count) {
			foreach (i; 0 .. count)
				version (Posix) {
					count++; // fix:0
				} else {
					count--;
				}
			count = 0;
		}
	}c, q{
		void test(int count) {
			foreach (i; 0 .. count) {
				version (Posix) {
					count++; // fix:0
				} else {
					count--;
				}
			}
			count = 0;
		}
	}c, sac);

	assertAutoFix(q{
		void test(int count) {
			foreach (i; 0 .. count)
				do {
					count--; // fix:0
				} while (count > 5);
			count++;
		}
	}c, q{
		void test(int count) {
			foreach (i; 0 .. count) {
				do {
					count--; // fix:0
				} while (count > 5);
			}
			count++;
		}
	}c, sac);
}

/// A `static foreach` that generates `case` labels keeps the `default` of its switch outside the braces
unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAutoFix;

	StaticAnalysisConfig sac = disabledConfig();
	sac.always_curly_check = Check.enabled;

	assertAutoFix(q{
		int test(string field) {
			switch (field) {
				static foreach (name; ["first", "second"])
					static if (name.length) {
			case name:
						return 1; // fix:0
					}
			default:
				return 0;
			}
		}
	}c, q{
		int test(string field) {
			switch (field) {
				static foreach (name; ["first", "second"]) {
					static if (name.length) {
			case name:
						return 1; // fix:0
					}
				}
			default:
				return 0;
			}
		}
	}c, sac);
}

/// With the allman brace style both braces go on their own line
unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAutoFix;

	StaticAnalysisConfig sac = disabledConfig();
	sac.always_curly_check = Check.enabled;
	sac.brace_style = "allman";

	assertAutoFix(q{
		void test(bool isDone)
		{
			if (isDone)
				return; // fix:0
		}
	}c, q{
		void test(bool isDone)
		{
			if (isDone)
			{
				return; // fix:0
			}
		}
	}c, sac);
}

/// A `try` and a `finally` without braces get them
unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAutoFix;

	StaticAnalysisConfig sac = disabledConfig();
	sac.always_curly_check = Check.enabled;

	assertAutoFix(q{
		int test(int count) {
			try
				return count + 1; // fix:0
			catch (Exception e) {
				return 0;
			}
		}
	}c, q{
		int test(int count) {
			try {
				return count + 1; // fix:0
			}
			catch (Exception e) {
				return 0;
			}
		}
	}c, sac);

	assertAutoFix(q{
		void test(int count) {
			try {
				count++;
			} finally
				count--; // fix:0
		}
	}c, q{
		void test(int count) {
			try {
				count++;
			} finally {
				count--; // fix:0
			}
		}
	}c, sac);
}
