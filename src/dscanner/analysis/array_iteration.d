module dscanner.analysis.array_iteration;

import dscanner.analysis.base;

/// Checks for `foreach` over `range.array`, which allocates a copy of the range only to walk it once
extern (C++) final class ArrayIterationCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"array_iteration_check";

	enum string KEY = "dscanner.performance.array_iteration";
	enum string MESSAGE = "`.array` allocates a copy only to iterate it; iterate the range directly.";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.ForeachStatement statement)
	{
		import dscanner.analysis.source_range : extentOf;

		if (isArrayCall(statement.aggr))
		{
			addErrorMessage(extentOf(source, statement.aggr), KEY, MESSAGE);
		}

		super.visit(statement);
	}

	/// True for `range.array`, `range.array()` and `array(range)`
	extern (D) private static bool isArrayCall(AST.Expression expression)
	{
		auto call = expression.isCallExp();
		auto callee = call is null ? expression : call.e1;
		auto member = callee.isDotIdExp();

		if (member !is null)
		{
			return member.ident.toString() == "array";
		}

		auto function_ = callee.isIdentifierExp();
		return call !is null && function_ !is null && function_.ident.toString() == "array";
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	StaticAnalysisConfig sac = disabledConfig();
	sac.array_iteration_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test(R)(R range, int[] values)
		{
			foreach (value; range.array) {} /+
			                ^^^^^^^^^^^ [warn]: %s +/
			foreach (value; range.array()) {} /+
			                ^^^^^^^^^^^^^ [warn]: %s +/
			foreach (value; array(range)) {} /+
			                ^^^^^^^^^^^^ [warn]: %s +/
			foreach (value; range) {}
			foreach (value; values) {}
			auto copy = range.array;
		}
	}c.format(
		ArrayIterationCheck!ASTCodegen.MESSAGE,
		ArrayIterationCheck!ASTCodegen.MESSAGE,
		ArrayIterationCheck!ASTCodegen.MESSAGE,
	), sac);
}
