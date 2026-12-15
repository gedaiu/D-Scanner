module dscanner.analysis.enforce;

import dscanner.analysis.base;

/// Checks for `if` statements without `else` whose only statement throws a new exception
extern (C++) class EnforceCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"enforce_check";

	enum string KEY = "dscanner.style.enforce";
	enum string MESSAGE = "if-throw can be replaced with enforce.";

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.IfStatement stmt)
	{
		auto thrown = soleThrow(stmt.ifbody);
		const throwsNewException = stmt.elsebody is null
			&& stmt.param is null
			&& thrown !is null
			&& (thrown.exp.isNewExp() !is null || thrown.exp.isNewAnonClassExp() !is null);
		if (throwsNewException)
			addErrorMessage([stmt.loc.fileOffset, stmt.loc.fileOffset + "if".length], KEY, MESSAGE);
		super.visit(stmt);
	}

	private AST.ThrowStatement soleThrow(AST.Statement body)
	{
		if (auto scoped = body.isScopeStatement())
			return soleThrow(scoped.statement);
		if (auto compound = body.isCompoundStatement())
			return compound.statements.length == 1 ? soleThrow(compound.statements[0]) : null;
		return body.isThrowStatement();
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.enforce_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			if (!x) throw new Exception("m"); /+
			^^ [warn]: if-throw can be replaced with enforce. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (!x) throw e;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (!x) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
			{
				throw new Exception("m");
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (!x)
			{
				log("failing");
				throw new Exception("m");
			}
			if (!y)
			{
				throw new Exception("m");
				log("unreachable");
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x) throw new Exception("m");
			else y();
			if (a) { throw new Exception("m"); } else { b(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) throw new Exception("m");
			else if (b) /+
			     ^^ [warn]: if-throw can be replaced with enforce. +/
				throw new Exception("m");
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try { work(); }
			catch (Exception e)
			{
				throw e;
			}
			try { work(); }
			catch (Exception e)
			{
				if (cond) throw e;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x)
			{
				foreach (item; items)
					throw new Exception("m");
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			static if (x) throw new Exception("m");
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int test()
		{
			if (x) return 1;
			if (y) assert(0);
			if (z) { return 2; }
			return 0;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x)
			{
			case 1:
				throw new Exception("m");
			default:
				break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() nothrow
		{
			if (x) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
				throw new Error("m");
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (ready) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
				throw new MyException("m", 42);
			if (!ready) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
				throw new Exception;
			if (!ready) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
				throw new Exception();
		}

		class C
		{
			void method()
			{
				if (!ready) /+
				^^ [warn]: if-throw can be replaced with enforce. +/
					throw new Exception("m");
			}
		}

		auto lambda = () { if (!ready) throw new Exception("m"); }; /+
		                   ^^ [warn]: if-throw can be replaced with enforce. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(Exception e)
		{
			if (auto cause = e.next) throw new Exception(cause.msg);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(bool ok)
		{
			if (!ok) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
				throw new class Exception { this() { super("bad"); } };
		}
	}c, sac);
}
