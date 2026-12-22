// Distributed under the Boost Software License, Version 1.0.
//	  (See accompanying file LICENSE_1_0.txt or copy at
//			http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.always_curly;

import dscanner.analysis.base;

extern (C++) class AlwaysCurlyCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"always_curly_check";

	private enum string KEY = "dscanner.style.always_curly";
	private enum string MESSAGE_POSTFIX = " must be follow by a BlockStatement aka. { }";

	private bool hasCurlyBraces;
	private bool inCurlyStatement;
	private bool isBraceOnOwnLine;

	///
	extern (D) this(string fileName, bool skipTests = false, bool isBraceOnOwnLine = false)
	{
		super(fileName, skipTests);
		this.isBraceOnOwnLine = isBraceOnOwnLine;
	}

	mixin VisitBraceStatement!(AST.IfStatement, "if");
	mixin VisitBraceStatement!(AST.ForStatement, "for");
	mixin VisitBraceStatement!(AST.ForeachStatement, "foreach");
	mixin VisitBraceStatement!(AST.ForeachRangeStatement, "foreach");
	mixin VisitBraceStatement!(AST.WhileStatement, "while");
	mixin VisitBraceStatement!(AST.DoStatement, "do");
	mixin VisitBraceStatement!(AST.Catch, "catch");

	private template VisitBraceStatement(NodeType, string nodeName)
	{
		override void visit(NodeType node)
		{
			auto oldHasCurlyBraces = hasCurlyBraces;
			auto oldInCurlyStatement = inCurlyStatement;
			hasCurlyBraces = false;
			inCurlyStatement = true;
			super.visit(node);

			static if (is(NodeType == AST.IfStatement))
				auto stmtBody = node.ifbody;
			else static if (is(NodeType == AST.Catch))
				auto stmtBody = node.handler;
			else
				auto stmtBody = node._body;

			if (!isBlock(stmtBody))
			{
				auto msg = nodeName ~ MESSAGE_POSTFIX;

				addErrorMessage(bodyRange(stmtBody), KEY, msg, [braceFix(stmtBody)]);
			}

			hasCurlyBraces = oldHasCurlyBraces;
			inCurlyStatement = oldInCurlyStatement;
		}
	}

	override void visit(AST.CompoundStatement cs)
	{
		if (inCurlyStatement)
		{
			hasCurlyBraces = true;
		}

		super.visit(cs);
	}

	override void visit(AST.TryCatchStatement tryCatchStatement)
	{
		auto oldHasCurlyBraces = hasCurlyBraces;
		auto oldInCurlyStatement = inCurlyStatement;
		hasCurlyBraces = false;
		inCurlyStatement = true;

		checkStatement(tryCatchStatement._body, "try");

		hasCurlyBraces = oldHasCurlyBraces;
		inCurlyStatement = oldInCurlyStatement;

		foreach (catchStatement; *tryCatchStatement.catches)
		{
			visit(catchStatement);
		}
	}

	override void visit(AST.TryFinallyStatement tryFinallyStatement)
	{
		auto oldHasCurlyBraces = hasCurlyBraces;
		auto oldInCurlyStatement = inCurlyStatement;

		if (tryFinallyStatement._body.isTryCatchStatement())
		{
			tryFinallyStatement._body.accept(this);
		}
		else
		{
			hasCurlyBraces = false;
			inCurlyStatement = true;
			checkStatement(tryFinallyStatement._body, "try");
		}

		hasCurlyBraces = false;
		inCurlyStatement = true;
		checkStatement(tryFinallyStatement.finalbody, "finally");

		hasCurlyBraces = oldHasCurlyBraces;
		inCurlyStatement = oldInCurlyStatement;
	}

	/// True when the statement is a `{ }` block, ignoring braces nested inside it such as lambda bodies
	extern (D) private static bool isBlock(AST.Statement statement)
	{
		return statement.isScopeStatement() !is null || statement.isCompoundStatement() !is null;
	}

	/// Wraps the statement in braces on their own lines, one indent level deeper than its owner
	extern (D) private AutoFix braceFix(AST.Statement statement)
	{
		import dscanner.analysis.source_range : indentAt, indentUnit, lineEndingOf;
		import std.ascii : isWhite;

		const start = statement.loc.fileOffset;
		size_t gapStart = start;

		while (gapStart > 0 && isWhite(source[gapStart - 1]))
		{
			gapStart--;
		}

		const indent = indentAt(source, gapStart);
		const lineEnding = lineEndingOf(source);
		const braceLead = isBraceOnOwnLine ? lineEnding ~ indent : " ";
		const opening = (braceLead ~ "{" ~ lineEnding ~ indent ~ indentUnit(source, indent)).idup;
		const closing = (lineEnding ~ indent ~ "}").idup;
		return AutoFix.replacement(gapStart, start, opening, "Wrap in braces")
			.concat(AutoFix.insertionAt(afterTrailingComment(endOf(statement)), closing));
	}

	/// Offset past a `//` comment that follows on the same line, so the comment stays with its statement
	extern (D) private size_t afterTrailingComment(size_t offset)
	{
		import std.algorithm : startsWith;
		import std.string : indexOfAny;

		size_t commentStart = offset;

		while (commentStart < source.length && (source[commentStart] == ' ' || source[commentStart] == '\t'))
		{
			commentStart++;
		}

		if (!source[commentStart .. $].startsWith("//"))
		{
			return offset;
		}

		const lineLength = source[commentStart .. $].indexOfAny("\r\n");
		return lineLength < 0 ? source.length : commentStart + lineLength;
	}

	/// Offset just past the statement, following nested bodies and `else` branches through the AST
	extern (D) private size_t endOf(AST.Statement statement)
	{
		import dscanner.analysis.source_range : balancedEnd, statementEnd;

		if (auto ifStatement = statement.isIfStatement())
		{
			return endOf(ifStatement.elsebody is null ? ifStatement.ifbody : ifStatement.elsebody);
		}

		if (auto loop = statement.isForStatement())
		{
			return endOf(loop._body);
		}

		if (auto loop = statement.isForeachStatement())
		{
			return endOf(loop._body);
		}

		if (auto loop = statement.isForeachRangeStatement())
		{
			return endOf(loop._body);
		}

		if (auto loop = statement.isWhileStatement())
		{
			return endOf(loop._body);
		}

		if (auto switchStatement = statement.isSwitchStatement())
		{
			return endOf(switchStatement._body);
		}

		if (auto tryFinally = statement.isTryFinallyStatement())
		{
			return endOf(tryFinally.finalbody);
		}

		if (auto tryCatch = statement.isTryCatchStatement())
		{
			return endOf((*tryCatch.catches)[$ - 1].handler);
		}

		if (auto conditional = statement.isConditionalStatement())
		{
			return endOf(conditional.elsebody is null ? conditional.ifbody : conditional.elsebody);
		}

		if (auto staticLoop = statement.isStaticForeachStatement())
		{
			return endOf(staticLoop.sfe.aggrfe is null ? staticLoop.sfe.rangefe : staticLoop.sfe.aggrfe);
		}

		if (auto doLoop = statement.isDoStatement())
		{
			return statementEnd(source, endOf(doLoop._body));
		}

		if (auto withStatement = statement.isWithStatement())
		{
			return endOf(withStatement._body);
		}

		if (auto synchronizedStatement = statement.isSynchronizedStatement())
		{
			return endOf(synchronizedStatement._body);
		}

		if (auto scopeGuard = statement.isScopeGuardStatement())
		{
			return endOf(scopeGuard.statement);
		}

		if (auto debugStatement = statement.isDebugStatement())
		{
			return endOf(debugStatement.statement);
		}

		if (auto label = statement.isLabelStatement())
		{
			return endOf(label.statement);
		}

		const start = statement.loc.fileOffset;
		return isBlock(statement) ? balancedEnd(source, start, start) : statementEnd(source, start);
	}

	/// Range of a statement written without braces, up to its `;`.
	extern (D) private size_t[2] bodyRange(AST.Statement statement)
	{
		import dscanner.analysis.source_range : findToken;
		import dmd.tokens : TOK;

		return [statement.loc.fileOffset, findToken(source, statement.loc.fileOffset, TOK.semicolon).end];
	}

	extern (D) private void checkStatement(AST.Statement statement, string statementName)
	{
		statement.accept(this);

		if (!hasCurlyBraces)
		{
			auto msg = statementName ~ MESSAGE_POSTFIX;
			addErrorMessage(bodyRange(statement), KEY, msg, [braceFix(statement)]);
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
