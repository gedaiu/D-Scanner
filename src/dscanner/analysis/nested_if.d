module dscanner.analysis.nested_if;

import dscanner.analysis.base;

/// Checks for `if` statements nested inside other `if` statements; `else if` chains and `static if` are fine
extern (C++) final class NestedIfCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"nested_if_check";

	enum string KEY = "dscanner.style.nested_if";
	enum string MESSAGE = "Nested if statement; use early returns or combine conditions.";

	int ifDepth;
	AST.IfStatement[] elseIfBranches;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	extern (D) private bool isElseIfBranch(AST.IfStatement stmt)
	{
		foreach (branch; elseIfBranches)
		{
			if (branch is stmt)
			{
				return true;
			}
		}

		return false;
	}

	override void visit(AST.IfStatement stmt)
	{

		const isNested = ifDepth > 0 && !isElseIfBranch(stmt);

		if (isNested)
		{
			addErrorMessage([stmt.loc.fileOffset, stmt.loc.fileOffset + "if".length], KEY, MESSAGE);
		}

		elseIfBranches ~= stmt.elsebody is null ? null : stmt.elsebody.isIfStatement();
		ifDepth++;
		super.visit(stmt);
		ifDepth--;
		elseIfBranches = elseIfBranches[0 .. $ - 1];
	}

	// every function, template, constructor, nested function and lambda starts a new nesting level
	override void visitFuncBody(AST.FuncDeclaration func)
	{
		const outerDepth = ifDepth;
		ifDepth = 0;
		super.visitFuncBody(func);
		ifDepth = outerDepth;
	}

	override void visit(AST.FuncLiteralDeclaration literal)
	{
		visit(cast(AST.FuncDeclaration) literal);
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.nested_if_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				if (b) {} /+
				^^ [warn]: Nested if statement; use early returns or combine conditions. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) {}
			else if (b) {}
			else if (c) {}
			else if (d) {}
			else {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				auto lambda = () { if (b) {} };
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) {}
			if (b) {}
			if (c) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				auto callback = delegate() { if (b) {} };
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				void inner()
				{
					if (b) {}
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				void inner()
				{
					struct Local
					{
						void method()
						{
							if (b) {}
						}
					}
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			static if (a)
			{
				if (b) {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				static if (b) {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			static if (a)
			{
				static if (b) {}
			}
			else static if (c) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			foreach (item; items)
			{
				if (item) {}
			}
			while (running)
			{
				if (a) {}
			}
			for (int i = 0; i < 10; i++)
			{
				if (a) {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (a)
			{
			case 1:
				if (b) {}
				break;
			default:
				if (c) {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) { return; }
			else if (b) { auto x = 1; }
			else { auto y = 2; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (items.any!(item => item.ready))
			{
			}
			if ((() { if (a) {} return true; })())
			{
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void first()
		{
			if (a) {}
		}

		void second()
		{
			if (b) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				if (b) {} /+
				^^ [warn]: Nested if statement; use early returns or combine conditions. +/
			}
			if (c) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) {}
			else
			{
				if (b) {} /+
				^^ [warn]: Nested if statement; use early returns or combine conditions. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				foreach (item; items)
				{
					if (item) {} /+
					^^ [warn]: Nested if statement; use early returns or combine conditions. +/
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				if (b) /+
				^^ [warn]: Nested if statement; use early returns or combine conditions. +/
				{
					if (c) {} /+
					^^ [warn]: Nested if statement; use early returns or combine conditions. +/
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) {}
			else if (b)
			{
				if (c) {} /+
				^^ [warn]: Nested if statement; use early returns or combine conditions. +/
			}
			else if (d) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				auto lambda = () { if (b) {} };
				if (c) {} /+
				^^ [warn]: Nested if statement; use early returns or combine conditions. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				static if (x)
				{
					if (b) {} /+
					^^ [warn]: Nested if statement; use early returns or combine conditions. +/
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void outer(bool b)
		{
			if (b)
			{
				void inner(T)(T x) { if (x) {} }
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void outer(bool b)
		{
			if (b)
			{
				struct Local
				{
					this(int x) { if (x) {} }
				}
			}
		}
	}c, sac);
}
