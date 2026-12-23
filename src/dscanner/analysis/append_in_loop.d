module dscanner.analysis.append_in_loop;

import std.meta : AliasSeq;
import dscanner.analysis.base;

/// Checks for `~=` inside a loop on an array that was not given a `reserve` call earlier in the function
extern (C++) final class AppendInLoopCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"append_in_loop_check";

	enum string KEY = "dscanner.performance.append_in_loop";
	enum string MESSAGE = "`%s ~=` inside a loop reallocates as the array grows; call `%s.reserve` before the loop.";

	int loopDepth;
	string[] reservedArrays;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	static foreach (NodeType; AliasSeq!(
		AST.ForStatement, AST.ForeachStatement, AST.ForeachRangeStatement, AST.WhileStatement,
		AST.DoStatement))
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
		import dscanner.analysis.source_range : extentOf;
		import std.algorithm.searching : canFind;
		import std.format : format;

		const target = append.e1.toString().idup;

		if (loopDepth > 0 && !reservedArrays.canFind(target))
		{
			addErrorMessage(extentOf(source, append.e1), KEY, MESSAGE.format(target, target));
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

}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	StaticAnalysisConfig sac = disabledConfig();
	sac.append_in_loop_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test(int[] values)
		{
			int[] result;
			foreach (value; values)
				result ~= value; /+
				^^^^^^ [warn]: %s +/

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
	}c.format(
		AppendInLoopCheck!ASTCodegen.MESSAGE.format("result", "result"),
	), sac);
}
