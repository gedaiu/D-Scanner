module dscanner.analysis.append_in_loop;

import dscanner.analysis.base;

/// Checks for `~=` inside a loop on an array that was not given a `reserve` call earlier in the function
extern (C++) class AppendInLoopCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"append_in_loop_check";

	enum string KEY = "dscanner.performance.append_in_loop";
	enum string MESSAGE = "`%s ~=` inside a loop reallocates as the array grows; call `%s.reserve` before the loop.";

	private int loopDepth;
	private string[] reservedArrays;

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	mixin VisitLoop!(AST.ForStatement);
	mixin VisitLoop!(AST.ForeachStatement);
	mixin VisitLoop!(AST.ForeachRangeStatement);
	mixin VisitLoop!(AST.WhileStatement);
	mixin VisitLoop!(AST.DoStatement);

	private template VisitLoop(NodeType)
	{
		override void visit(NodeType statement)
		{
			loopDepth++;
			super.visit(statement);
			loopDepth--;
		}
	}

	override void visitFuncBody(AST.FuncDeclaration func)
	{
		const outerDepth = loopDepth;
		auto outerReserved = reservedArrays;
		loopDepth = 0;
		reservedArrays = null;
		super.visitFuncBody(func);
		loopDepth = outerDepth;
		reservedArrays = outerReserved;
	}

	override void visit(AST.CallExp call)
	{
		const reserved = reservedName(call);

		if (reserved.length > 0)
		{
			reservedArrays ~= reserved;
		}

		super.visit(call);
	}

	override void visit(AST.CatAssignExp append)
	{
		import std.algorithm.searching : canFind;
		import std.format : format;

		const target = append.e1.toString().idup;

		if (loopDepth > 0 && !reservedArrays.canFind(target))
		{
			addErrorMessage(extentOf(append.e1), KEY, MESSAGE.format(target, target));
		}

		super.visit(append);
	}

	/// The array named by `array.reserve(n)` or `reserve(array, n)`, empty for any other call
	extern (D) private static string reservedName(AST.CallExp call)
	{
		auto member = call.e1.isDotIdExp();

		if (member !is null && member.ident.toString() == "reserve")
		{
			return member.e1.toString().idup;
		}

		auto function_ = call.e1.isIdentifierExp();
		const hasArguments = call.arguments !is null && call.arguments.length > 0;

		if (function_ !is null && function_.ident.toString() == "reserve" && hasArguments)
		{
			return (*call.arguments)[0].toString().idup;
		}

		return null;
	}

	extern (D) private size_t[2] extentOf(AST.Expression expression)
	{
		import source_range = dscanner.analysis.source_range;

		return source_range.extentOf(source, expression);
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.append_in_loop_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test(int[] values)
		{
			int[] result;
			foreach (value; values)
				result ~= value; /+
				^^^^^^ [warn]: `result ~=` inside a loop reallocates as the array grows; call `result.reserve` before the loop. +/

			int[] squares;
			squares.reserve(values.length);
			foreach (value; values)
				squares ~= value * value;

			int[] cubes;
			reserve(cubes, values.length);
			while (cubes.length < 3)
				cubes ~= 1;

			int[] once;
			once ~= 1;
		}
	}c, sac);
}
