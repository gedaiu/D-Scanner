//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.logic_precedence;

import dscanner.analysis.base;
import dscanner.analysis.source_range : extentOf;
import dscanner.analysis.helpers;

/// Flags mixed `&&` and `||` expressions without explicit grouping.
extern (C++) final class LogicPrecedenceCheck(AST) : BaseAnalyzerDmd
{
	enum string KEY = "dscanner.confusing.logical_precedence";
	mixin AnalyzerInfo!"logical_precedence_check";
	alias visit = BaseAnalyzerDmd.visit;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.LogicalExp le)
	{
		import dmd.tokens : EXP;

		scope (success) super.visit(le);

		auto left = le.e1.isLogicalExp();

		if (left)
		{
			left = left.op == EXP.andAnd ? left : null;
		}

		auto right = le.e2.isLogicalExp();

		if (right)
		{
			right = right.op == EXP.andAnd ? right : null;
		}

		if (le.op != EXP.orOr)
		{
			return;
		}

		if (!left && !right)
		{
			return;
		}

		const leftHasParens = left && left.parens;

		if (leftHasParens || (right && right.parens))
		{
			return;
		}

		const leftHasNoOperand = left !is null && left.e2 is null;

		if (leftHasNoOperand && (right !is null && right.e2 is null))
		{
			return;
		}

		addErrorMessage(extentOf(source, le),
				KEY, "Use parenthesis to clarify this expression.");
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.logical_precedence_check = Check.enabled;
	assertAnalyzerWarningsDMD(q{
		void testFish()
		{
			if (a && b || c) {} /+
			    ^^^^^^^^^^^ [warn]: Use parenthesis to clarify this expression. +/
			if ((a && b) || c) {} // Good
			if (b || c && d) {} /+
			    ^^^^^^^^^^^ [warn]: Use parenthesis to clarify this expression. +/
			if (b || (c && d)) {} // Good
		}
	}c, sac);
	stderr.writeln("Unittest for LogicPrecedenceCheck passed.");
}
