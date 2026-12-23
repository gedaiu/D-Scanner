//          Copyright Brian Schott (Hackerpilot) 2016.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.lambda_return_check;

import dscanner.analysis.base;
import dscanner.analysis.source_range : lexFileTokens;
import dmd.tokens : Token, TOK;
import dscanner.analysis.source_range : findToken;

/// Reports ambiguous return syntax in lambda bodies.
extern (C++) final class LambdaReturnCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"lambda_return_check";

	private enum KEY = "dscanner.confusing.lambda_returns_lambda";
	private enum MSG = "This lambda returns a lambda. Add parenthesis to clarify.";

	Token[] tokens;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
		tokens = lexFileTokens(fileName);
	}

	override void visit(AST.FuncLiteralDeclaration lambda)
	{

		super.visit(lambda);

		if (lambda.fbody.isReturnStatement() is null)
		{
			return;
		}

		const start = arrowBeforeBody(tokens, lambda.loc.fileOffset, lambda.endloc.fileOffset);

		if (start == size_t.max)
		{
			return;
		}

		auto firstParam = (*(lambda.getParameterList().parameters))[0];
		auto removeArrow = AutoFix.replacement(start, start + 3, "", "Remove arrow (use function body)");
		auto fix = hasParensOnParams(firstParam) ? removeArrow : AutoFix.insertionAt(firstParam.loc.fileOffset, "(")
			.concat(AutoFix.insertionAt(start - 1, ")"))
			.concat(removeArrow);

		addErrorMessage(
			[lambda.loc.fileOffset, findToken(source, start, TOK.leftCurly).end], KEY, MSG,
			[fix, AutoFix.insertionAt(start + 2, " ()")]
		);
	}

	private bool hasParensOnParams(AST.Parameter param)
	{
		int idx;

		foreach (token; tokens)
		{
			if (token.loc.fileOffset == param.loc.fileOffset)
			{
				break;
			}

			idx++;
		}

		return tokens[idx - 1].value == TOK.leftParenthesis && tokens[idx - 2].value == TOK.leftParenthesis;
	}
}

private size_t arrowBeforeBody(Token[] tokens, size_t begin, size_t end)
{
	size_t arrow = size_t.max;
	bool hasBrace;

	foreach (token; tokens)
	{
		const offset = token.loc.fileOffset;

		if (offset <= begin || offset >= end)
		{
			continue;
		}

		if (arrow == size_t.max)
		{
			arrow = token.value == TOK.goesTo ? offset : size_t.max;
			continue;
		}

		if (token.value == TOK.leftParenthesis)
		{
			return size_t.max;
		}

		hasBrace |= token.value == TOK.leftCurly;
	}

	return hasBrace ? arrow : size_t.max;
}

unittest
{
	import dscanner.analysis.config : Check, disabledConfig, StaticAnalysisConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, assertAutoFix;
	import std.stdio : stderr;
	import std.format : format;

	StaticAnalysisConfig sac = disabledConfig();
	sac.lambda_return_check = Check.enabled;
	auto msg = "This lambda returns a lambda. Add parenthesis to clarify.";

	assertAnalyzerWarningsDMD(q{
		void main()
		{
			int[] b;
			auto a = b.map!(a => { return a * a + 2; }).array(); /+
			                ^^^^^^ [warn]: %s +/
			pragma(msg, typeof(a => { return a; })); /+
			                   ^^^^^^ [warn]: %s +/
			pragma(msg, typeof((a) => { return a; })); /+
			                   ^^^^^^^^ [warn]: %s +/
			pragma(msg, typeof({ return a; }));
			pragma(msg, typeof(a => () { return a; }));
			b.map!(a => a * 2);
		}
	}c.format(msg, msg, msg), sac);

	assertAutoFix(q{
		void main()
		{
			int[] b;
			auto a = b.map!(a => { return a * a + 2; }).array(); // fix:0
			auto a = b.map!(a => { return a * a + 2; }).array(); // fix:1
			pragma(msg, typeof(a => { return a; })); // fix:0
			pragma(msg, typeof(a => { return a; })); // fix:1
			pragma(msg, typeof((a) => { return a; })); // fix:0
			pragma(msg, typeof((a) => { return a; })); // fix:1
		}
	}c, q{
		void main()
		{
			int[] b;
			auto a = b.map!((a) { return a * a + 2; }).array(); // fix:0
			auto a = b.map!(a => () { return a * a + 2; }).array(); // fix:1
			pragma(msg, typeof((a) { return a; })); // fix:0
			pragma(msg, typeof(a => () { return a; })); // fix:1
			pragma(msg, typeof((a) { return a; })); // fix:0
			pragma(msg, typeof((a) => () { return a; })); // fix:1
		}
	}c, sac);

	stderr.writeln("Unittest for LambdaReturnCheck passed.");
}
