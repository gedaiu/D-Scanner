module dscanner.analysis.nested_loop;

import std.meta : AliasSeq;
import dscanner.analysis.base;
import dmd.tokens : TOK;

/// Checks for loops nested inside other loops; `static foreach` is compile-time and never counts
extern (C++) final class NestedLoopCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"nested_loop_check";

	enum string KEY = "dscanner.style.nested_loop";
	enum string MESSAGE = "Nested loop; extract the inner loop into a function or use range algorithms.";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	int loopDepth;

	static foreach (NodeType; AliasSeq!(
		AST.ForStatement, AST.ForeachStatement, AST.ForeachRangeStatement, AST.WhileStatement,
		AST.DoStatement))
	{
		override void visit(NodeType stmt)
		{
			if (compileTime.isCompileTimeLoop(stmt))
			{
				return super.visit(stmt);
			}

			if (loopDepth > 0)
			{
				addErrorMessage([stmt.loc.fileOffset, stmt.loc.fileOffset + LoopKeyword.keywordOf(stmt).length],
					KEY, MESSAGE);
			}

			loopDepth++;
			super.visit(stmt);
			loopDepth--;
		}
	}

	override void visit(AST.StaticForeachStatement stmt)
	{
		compileTime.compileTimeLoops ~= [stmt.sfe.aggrfe, stmt.sfe.rangefe];
		super.visit(stmt);
		compileTime.compileTimeLoops = compileTime.compileTimeLoops[0 .. $ - 2];
	}

	override void visitFuncBody(AST.FuncDeclaration func)
	{
		const outerDepth = loopDepth;
		loopDepth = 0;
		super.visitFuncBody(func);
		loopDepth = outerDepth;
	}

	override void visit(AST.FuncLiteralDeclaration literal)
	{
		visit(cast(AST.FuncDeclaration) literal);
	}

	private extern (D) static struct LoopKeyword
	{
		static string keywordOf(AST.ForeachRangeStatement stmt) => foreachKeyword(stmt.op);

		static string keywordOf(AST.ForeachStatement stmt) => foreachKeyword(stmt.op);

		static string keywordOf(AST.DoStatement) => "do";

		static string keywordOf(AST.WhileStatement) => "while";

		static string keywordOf(AST.ForStatement) => "for";

		static string foreachKeyword(TOK op) => op == TOK.foreach_reverse_ ? "foreach_reverse" : "foreach";
	}

	private extern (D) static struct CompileTimeLoops
	{
		AST.Statement[] compileTimeLoops;

		bool isCompileTimeLoop(AST.Statement stmt)
		{

			foreach (loop; compileTimeLoops)
			{
				if (loop is stmt)
				{
					return true;
				}
			}

			return false;
		}
	}

	CompileTimeLoops compileTime;
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.nested_loop_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			for (int i = 0; i < 10; i++)
			{
				for (int j = 0; j < 10; j++) {} /+
				^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				foreach (item; items) {} /+
				^^^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				foreach_reverse (item; items) {} /+
				^^^^^^^^^^^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				foreach (i; 0 .. n) {} /+
				^^^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				while (running) {} /+
				^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				do {} while (running); /+
				^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;) {}
			foreach (a; b) {}
			while (c) {}
			foreach_reverse (d; e) {}
			foreach (i; 0 .. n) {}
			do {} while (f);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				auto lambda = () { for (;;) {} };
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				auto callback = delegate() { while (a) {} };
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				void inner()
				{
					foreach (a; b) {}
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				void inner()
				{
					struct Local
					{
						void method()
						{
							while (a) {}
						}
					}
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			static foreach (i; 0 .. 3)
			{
				for (;;) {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				static foreach (i; 0 .. 3) {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			static foreach (i; 0 .. 3)
			{
				static foreach (j; 0 .. 3) {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			static foreach (i; 0 .. 3)
			{
				static foreach (j; 0 .. 3)
				{
					while (a) {}
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				for (;;) {}
			}
			switch (b)
			{
			case 1:
				while (c) {}
				break;
			default:
				foreach (d; e) {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			foreach (item; items)
			{
				item.children.each!(child => child.run());
				auto names = item.children.map!(child => child.name);
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			outer: for (;;) {}
			inner: for (;;) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			outer: foreach (a; b) { break outer; }
			inner: while (c) { continue inner; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			do {} while (a);
			while (b) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			while (a) {}
			do {} while (b);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void first()
		{
			for (;;) {}
		}

		void second()
		{
			for (;;) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				if (a)
				{
					for (;;) {} /+
					^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				switch (a)
				{
				default:
					while (b) {} /+
					^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			foreach (a; b)
			{
				foreach (c; d) {} /+
				^^^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			while (a)
			{
				do {} while (b); /+
				^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			do
			{
				while (a) {} /+
				^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			} while (b);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			foreach_reverse (a; b)
			{
				foreach_reverse (c; d) {} /+
				^^^^^^^^^^^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			foreach (i; 0 .. n)
			{
				foreach (j; 0 .. m) {} /+
				^^^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				for (;;) /+
				^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
				{
					while (a) {} /+
					^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				auto lambda = () { for (;;) {} };
				while (a) {} /+
				^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				static foreach (i; 0 .. 3)
				{
					foreach (a; b) {} /+
					^^^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;;)
			{
				for (;;) {} /+
				^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			}
			for (;;) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void outer()
		{
			for (;;)
			{
				void inner(T)(T n) { while (n--) {} }
				break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void outer()
		{
			for (;;)
			{
				struct Local
				{
					this(int n) { while (n--) {} }
				}
			}
		}
	}c, sac);
}
