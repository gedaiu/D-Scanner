// Copyright Chris Wright (dhasenan) 2016.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.static_if_else;

import dscanner.analysis.base;
import dscanner.analysis.source_range : FileTokens, lexFileTokens;
import dmd.tokens : Token, TOK;
import std.algorithm;
import std.array;

/// Flags a runtime `else if` following a `static if`.
extern (C++) final class StaticIfElse(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"static_if_else_check";

	Token[] tokens;

	private enum KEY = "dscanner.suspicious.static_if_else";
	private	enum MESSAGE = "Mismatched static if. Use 'else static if' here.";

	extern(D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
		tokens = lexFileTokens(fileName, FileTokens.whitespace);
	}

	override void visit(AST.UserAttributeDeclaration userAttribute)
	{
		if (shouldIgnoreDecl(userAttribute, KEY))
		{
			return;
		}

		super.visit(userAttribute);
	}

	override void visit(AST.Module mod)
	{
		if (shouldIgnoreDecl(mod.userAttribDecl(), KEY))
		{
			return;
		}

		super.visit(mod);
	}

	override void visit(AST.ConditionalStatement s)
	{

		if (!s.condition.isStaticIfCondition())
		{
			super.visit(s);
			return;
		}

		s.condition.accept(this);

		if (s.ifbody)
		{
			s.ifbody.accept(this);
		}

		if (!s.elsebody)
		{
			return;
		}

		auto ifStmt = s.elsebody.isIfStatement();

		if (!ifStmt)
		{
			return s.elsebody.accept(this);
		}

		import std.array : appender;

		size_t first;

		while (first < tokens.length && tokens[first].loc.linnum < s.loc.linnum)
		{
			first++;
		}

		size_t last = first;

		while (last < tokens.length && tokens[last].loc.fileOffset <= ifStmt.endloc.fileOffset)
		{
			last++;
		}

		auto tokenRange = tokens[first .. last];
		size_t elseIndex;

		while (elseIndex < tokenRange.length && tokenRange[elseIndex].value != TOK.else_)
		{
			elseIndex++;
		}

		size_t tabs;

		foreach_reverse (token; tokenRange[0 .. elseIndex])
		{
			if (token.value != TOK.whitespace)
			{
				break;
			}

			tabs += token.ptr[0] == '\t';
		}

		auto indent = appender!string();

		foreach (index; 1 .. tabs)
		{
			indent.put('\t');
		}

		const lineTerminator = source.canFind("\r\n") ? "\r\n" : "\n";

		const braceEnd = "}" ~ lineTerminator ~ indent.data;
		AutoFix autofix2 =
			AutoFix.insertionAt(ifStmt.endloc.fileOffset, braceEnd, "Wrap '{}' block around 'if'");

		foreach (token; tokenRange[elseIndex .. $])
		{
			if (token.ptr[0] == '\n')
			{
				autofix2 = autofix2.concat(AutoFix.insertionAt(token.loc.fileOffset + 1, "\t"));
			}
		}

		const braceStart = " {" ~ lineTerminator ~ indent.data ~ "\t\t";
		autofix2 = autofix2.concat(AutoFix.insertionAt(ifStmt.loc.fileOffset, braceStart));

		auto body_ = ifStmt.ifbody;
		auto ifRange = tokenRange;

		while (ifRange.length && ifRange[0].loc.fileOffset < body_.loc.fileOffset)
		{
			ifRange = ifRange[1 .. $];
		}

		auto indentOffset = body_.loc.fileOffset;

		if (ifRange[0].value == TOK.leftCurly)
		{
			int idx = 1;

			while (ifRange[idx].value == TOK.whitespace)
			{
				idx++;
			}

			indentOffset = ifRange[idx].loc.fileOffset;
		}

		autofix2 = autofix2.concat(AutoFix.insertionAt(indentOffset, "\t"));

		import std.string : stripRight;

		const elseOffset = cast(ptrdiff_t) source[0 .. ifStmt.loc.fileOffset].stripRight.length - "else".length;
		addErrorMessage(
			[elseOffset, ifStmt.loc.fileOffset + "if".length], KEY, MESSAGE,
			[AutoFix.insertionAt(ifStmt.loc.fileOffset, "static "), autofix2]
		);

		s.elsebody.accept(this);
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, assertAutoFix;
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.static_if_else_check = Check.enabled;
	assertAnalyzerWarningsDMD(q{
		void foo() {
			static if (false)
				auto a = 0;
			else if (true) /+
			^^^^^^^ [warn]: Mismatched static if. Use 'else static if' here. +/
				auto b = 1;
		}
	}c, sac);

	// Explicit braces, so no warning.
	assertAnalyzerWarningsDMD(q{
		void foo() {
			static if (false)
				auto a = 0;
			else {
				if (true)
					auto b = 1;
			}
		}
	}c, sac);

	assertAutoFix(q{
		void foo() {
			static if (false)
				auto a = 0;
			else if (true) // fix:0
				auto b = 1;
		}
		void bar() {
			static if (false)
				auto a = 0;
			else if (true) // fix:1
				auto b = 1;
		}
		void baz() {
			static if (false)
				auto a = 0;
			else if (true) { // fix:1
				auto b = 1;
			}
		}
	}c, q{
		void foo() {
			static if (false)
				auto a = 0;
			else static if (true) // fix:0
				auto b = 1;
		}
		void bar() {
			static if (false)
				auto a = 0;
			else {
				if (true) // fix:1
					auto b = 1;
			}
		}
		void baz() {
			static if (false)
				auto a = 0;
			else {
				if (true) { // fix:1
					auto b = 1;
				}
			}
		}
	}c, sac);

	// the inserted line breaks follow the source, whatever the platform
	assertAutoFix(
		"void bar() {\r\n\tstatic if (false)\r\n\t\tauto a = 0;\r\n\telse if (true) // fix:1\r\n\t\tauto "
			~ "b = 1;\r\n}\r\n",
		"void bar() {\r\n\tstatic if (false)\r\n\t\tauto a = 0;\r\n\telse {\r\n\t\tif (true) // fix:1\r\n"
			~ "\t\t\tauto b = 1;\r\n\t}\r\n}\r\n",
		sac);

	stderr.writeln("Unittest for StaticIfElse passed.");
}
