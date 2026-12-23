// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.cyclomatic_complexity;

import std.meta : AliasSeq;
import dscanner.analysis.base;
import dscanner.analysis.source_range : tokenAt;
import dmd.location : Loc;
import std.format;

// Counting conventions adapted from CyVis (cyvis.sourceforge.net) and gocyclo (github.com/fzipp/gocyclo).

/// Counts branches, jumps, exits and function literals against a per-function complexity limit.
extern (C++) final class CyclomaticComplexityCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"cyclomatic_complexity";

	/// Warn when a function's complexity exceeds this value.
	immutable int maxCyclomaticComplexity;

	private enum string KEY = "dscanner.metric.cyclomatic_complexity";
	private enum string MESSAGE = "Cyclomatic complexity of this function is %s.";

	int[] complexityStack = [0];
	bool[] inLoop = [false];

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, int maxCyclomaticComplexity = 50)
	{
		super(fileName, testCode);
		this.maxCyclomaticComplexity = maxCyclomaticComplexity;
	}

	override void visit(AST.TemplateDeclaration templateDecl)
	{
		foreach (member; *templateDecl.members)
		{
			member.accept(this);
		}
	}

	override void visit(AST.FuncDeclaration funDecl)
	{
		if (funDecl.fbody is null)
		{
			return;
		}

		analyzeFunctionBody(funDecl.fbody, funDecl.loc);
	}

	override void visit(AST.UnitTestDeclaration unitTestDecl)
	{
		if (testCode == TestCode.skip)
		{
			return;
		}

		analyzeFunctionBody(unitTestDecl.fbody, unitTestDecl.loc);
	}

	private void analyzeFunctionBody(AST.Statement functionBody, Loc location)
	{
		void testComplexity(size_t[2] range)
		{
			auto complexity = complexityStack[$ - 1];

			if (complexity > maxCyclomaticComplexity)
			{
				addErrorMessage(range, KEY, format!MESSAGE(complexity));
			}
		}

		complexityStack.assumeSafeAppend ~= 1;
		inLoop.assumeSafeAppend ~= false;
		scope (exit)
		{
			complexityStack.length--;
			inLoop.length--;
		}

		functionBody.accept(this);
		const nameToken = tokenAt(source, location.fileOffset);
		testComplexity([nameToken.start, nameToken.end]);
	}

	override void visit(AST.FuncExp funcExp)
	{
		if (funcExp.fd is null)
		{
			return;
		}

		complexityStack[$ - 1]++;
		funcExp.fd.accept(this);
	}

	static foreach (NodeType; AliasSeq!(
		AST.IfStatement, AST.LogicalExp, AST.CondExp, AST.CaseStatement, AST.CaseRangeStatement,
		AST.ReturnStatement, AST.ContinueStatement, AST.GotoStatement, AST.TryFinallyStatement,
		AST.ThrowExp))
	{
		override void visit(NodeType nodeType)
		{
			complexityStack[$ - 1]++;
			super.visit(nodeType);
		}
	}



	override void visit(AST.SwitchStatement switchStatement)
	{
		inLoop.assumeSafeAppend ~= false;
		scope (exit)
			inLoop.length--;

		switchStatement.condition.accept(this);
		switchStatement._body.accept(this);
	}

	override void visit(AST.BreakStatement breakStatement)
	{
		if (!inLoop[$ - 1])
		{
			return;
		}

		complexityStack[$ - 1]++;
	}

	override void visit(AST.TryCatchStatement tryCatchStatement)
	{
		tryCatchStatement._body.accept(this);

		if (tryCatchStatement.catches !is null)
		{
			foreach (catchStatement; *(tryCatchStatement.catches))
			{
				complexityStack[$ - 1]++;
				catchStatement.handler.accept(this);
			}
		}
	}

	override void visit(AST.StaticForeachStatement staticForeachStatement)
	{
		// Visiting the embedded foreach statement would count a static loop as a runtime branch.
		return;
	}

	static foreach (NodeType; AliasSeq!(
		AST.DoStatement, AST.WhileStatement, AST.ForStatement, AST.ForeachRangeStatement,
		AST.ForeachStatement))
	{
		override void visit(NodeType nodeType)
		{
			inLoop.assumeSafeAppend ~= true;
			scope (exit)
				inLoop.length--;

			complexityStack[$ - 1]++;
			super.visit(nodeType);
		}
	}


}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.cyclomatic_complexity = Check.enabled;
	sac.max_cyclomatic_complexity = 0;

	// TODO: Remove redundant tests and break down remaining tests in individual assertions
	assertAnalyzerWarningsDMD(q{
unittest /+
^^^^^^^^ [warn]: Cyclomatic complexity of this function is 1. +/
{
}

// unit test
unittest /+
^^^^^^^^ [warn]: Cyclomatic complexity of this function is 1. +/
{
	writeln("hello");
	writeln("world");
}

void main(string[] args) /+
     ^^^^ [warn]: Cyclomatic complexity of this function is 3. +/
{
	if (!args.length)
		return;
	writeln("hello ", args);
}

unittest /+
^^^^^^^^ [warn]: Cyclomatic complexity of this function is 1. +/
{
	// static if / static foreach does not increase cyclomatic complexity
	static if (stuff)
		int a;
	int a;
}

unittest /+
^^^^^^^^ [warn]: Cyclomatic complexity of this function is 2. +/
{
	foreach (i; 0 .. 2)
	{
	}
	int a;
}

unittest /+
^^^^^^^^ [warn]: Cyclomatic complexity of this function is 3. +/
{
	foreach (i; 0 .. 2)
	{
		break;
	}
	int a;
}

unittest /+
^^^^^^^^ [warn]: Cyclomatic complexity of this function is 2. +/
{
	switch (x)
	{
	case 1:
		break;
	default:
		break;
	}
	int a;
}

// Template, other (tested) stuff
bool shouldRun(check : BaseAnalyzer)( /+
     ^^^^^^^^^ [warn]: Cyclomatic complexity of this function is 20. +/
	string moduleName, const ref StaticAnalysisConfig config)
{
	enum string a = check.name;

	if (mixin("config." ~ a) == Check.disabled)
		return false;

	// By default, run the check
	if (!moduleName.length)
		return true;

	auto filters = mixin("config.filters." ~ a);

	// Check if there are filters are defined
	// filters starting with a comma are invalid
	if (filters.length == 0 || filters[0].length == 0)
		return true;

	auto includers = filters.filter!(f => f[0] == '+').map!(f => f[1..$]);
	auto excluders = filters.filter!(f => f[0] == '-').map!(f => f[1..$]);

	// exclusion has preference over inclusion
	if (!excluders.empty && excluders.any!(s => moduleName.canFind(s)))
		return false;

	if (!includers.empty)
		return includers.any!(s => moduleName.canFind(s));

	// by default: include all modules
	return true;
}
}c, sac);

	assertAnalyzerWarningsDMD(q{
		// goto, return
		void returnGoto() // [warn]: Cyclomatic complexity of this function is 3.
		{
			goto hello;
			int a = 0;
			a += 9;

		hello:
			return;
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		// if, else, ternary operator
		void ifElseTernary() // [warn]: Cyclomatic complexity of this function is 4.
		{
			if (1 > 2)
			{
				int a;
			}
			else if (2 > 1)
			{
				int b;
			}
			else
			{
				int c;
			}

			int d = true ? 1 : 2;
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		// static if and static foreach don't increase cyclomatic complexity
		void staticIfFor() // [warn]: Cyclomatic complexity of this function is 1.
		{
			static if (stuff)
				int a;

			int b;

			static foreach(i; 0 .. 10)
			{
				pragma(msg, i);
			}
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		// function literal (lambda)
		void lambda() // [warn]: Cyclomatic complexity of this function is 2.
		{
			auto x = (int a) => a + 1;
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		// loops: for, foreach, while, do - while
		void controlFlow() // [warn]: Cyclomatic complexity of this function is 7.
		{
			int x = 0;

			for (int i = 0; i < 100; i++)
			{
				i++;
			}

			foreach (i; 0 .. 2)
			{
				x += i;
				continue;
			}

			while (true)
			{
				break;
			}

			do
			{
				int x = 0;
			} while (true);
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		// switch - case
		void switchCaseCaseRange() // [warn]: Cyclomatic complexity of this function is 5.
		{
			switch (x)
			{
			case 1:
				break;
			case 2:
			case 3:
				break;
			case 7: .. case 10:
				break;
			default:
				break;
			}
			int a;
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		// if, else, logical expressions
		void ifConditions() // [warn]: Cyclomatic complexity of this function is 5.
		{
			if (true && false)
			{
				doX();
			}
			else if (true || false)
			{
				doY();
			}
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		// catch, throw
		void throwCatch() // [warn]: Cyclomatic complexity of this function is 5.
		{
			int x;
			try
			{
				x = 5;
			}
			catch (Exception e)
			{
				x = 7;
			}
			catch (Exception a)
			{
				x = 8;
			}
			catch (Exception x)
			{
				throw new Exception("Exception");
			}
			finally
			{
				x = 9;
			}
		}
	}c, sac);

	stderr.writeln("Unittest for CyclomaticComplexityCheck passed.");
}
