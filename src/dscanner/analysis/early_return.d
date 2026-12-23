module dscanner.analysis.early_return;

import dscanner.analysis.base;

/// Checks for functions whose whole body is a single `if` without `else`
extern (C++) final class EarlyReturnCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"early_return_check";

	enum string KEY = "dscanner.style.early_return";
	enum string MESSAGE = "Function body is a single if; invert the condition and return early.";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visitFuncBody(AST.FuncDeclaration func)
	{
		super.visitFuncBody(func);
		auto body_ = func.fbody ? func.fbody.isCompoundStatement() : null;

		if (body_ is null || body_.statements.length != 1 || func.isUnitTestDeclaration() !is null)
		{
			return;
		}

		auto soleIf = body_.statements.opIndex(0).isIfStatement();

		if (soleIf is null || soleIf.elsebody !is null)
		{
			return;
		}

		if (GuardClause.isEmptyBlock(soleIf.ifbody) || GuardClause.isGuardClause(soleIf.ifbody))
		{
			return;
		}

		addErrorMessage([soleIf.loc.fileOffset, soleIf.loc.fileOffset + "if".length], KEY, MESSAGE);
	}

	override void visit(AST.FuncLiteralDeclaration literal)
	{
		visit(cast(AST.FuncDeclaration) literal);
	}

	private extern (D) static struct GuardClause
	{
		static bool isEmptyBlock(AST.Statement stmt)
		{
			auto scoped = stmt.isScopeStatement();
			auto block = scoped ? scoped.statement.isCompoundStatement() : stmt.isCompoundStatement();
			return block !is null && block.statements.length == 0;
		}

		static bool isGuardClause(AST.Statement stmt)
		{
			if (auto scoped = stmt.isScopeStatement())
			{
				return isGuardClause(scoped.statement);
			}

			if (auto block = stmt.isCompoundStatement())
			{
				return block.statements.length == 1 && isGuardClause(block.statements.opIndex(0));
			}

			return stmt.isReturnStatement() !is null || stmt.isThrowStatement() !is null;
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.early_return_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) /+
			^^ [warn]: Function body is a single if; invert the condition and return early. +/
			{
				work();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a)
			{
				work();
			}
			else
			{
				other();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto callback = delegate() {
				if (a) /+
				^^ [warn]: Function body is a single if; invert the condition and return early. +/
				{
					work();
				}
			};
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Widget
		{
			void method()
			{
				if (a) /+
				^^ [warn]: Function body is a single if; invert the condition and return early. +/
				{
					work();
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void outer()
		{
			void inner()
			{
				if (a) /+
				^^ [warn]: Function body is a single if; invert the condition and return early. +/
				{
					work();
				}
			}
			inner();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) /+
			^^ [warn]: Function body is a single if; invert the condition and return early. +/
			{
				first();
				second();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) /+
			^^ [warn]: Function body is a single if; invert the condition and return early. +/
				work();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) {}
			else if (b) { work(); }
			else { other(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) { work(); }
			other();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			prepare();
			if (a) { work(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			static if (a) { work(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() {}
		void declaredOnly();
		void single() { work(); }
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			foreach (item; items)
			{
				if (item) { work(); }
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		auto lambda = (int x) => x ? 1 : 2;
		auto shorthand = x => x ? 1 : 2;
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			version (linux) { if (a) { work(); } }
		}
		void other()
		{
			debug { if (a) { work(); } }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void save(T)(T ready)
		{
			if (ready) /+
			^^ [warn]: Function body is a single if; invert the condition and return early. +/
			{
				assert(ready);
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Widget
		{
			this(int x)
			{
				if (x) /+
				^^ [warn]: Function body is a single if; invert the condition and return early. +/
				{
					work();
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void first(bool done)
		{
			if (done) return;
		}
		int second(bool done)
		{
			if (done) { return 1; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(bool ok)
		{
			if (!ok) throw new Exception("bad");
		}
	}c, sac);
}
