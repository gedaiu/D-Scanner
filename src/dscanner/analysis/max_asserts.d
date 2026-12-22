module dscanner.analysis.max_asserts;

import dscanner.analysis.base;
import dscanner.analysis.source_range : findToken;
import dmd.tokens : TOK;
import std.algorithm.searching : startsWith;
import std.format : format;

/**
 * Checks for unittest blocks containing more than a configurable number of `assert` expressions.
 *
 * The check only ever looks at unittests, so it ignores `skipTests` and always visits them.
 */
extern (C++) class MaxAssertsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"max_asserts_check";

	enum string KEY = "dscanner.style.max_asserts";
	enum string MESSAGE = "Unittest has %s asserts; the maximum is %s.";

	immutable int maxAsserts;

	extern (D) this(string fileName, int maxAsserts = 10)
	{
		super(fileName);
		this.maxAsserts = maxAsserts;
	}

	private int assertCount;

	override void visit(AST.UnitTestDeclaration unitTest)
	{
		const outerCount = assertCount;
		assertCount = 0;
		super.visit(unitTest);

		if (assertCount > maxAsserts)
		{
			const keyword = findToken(source, unitTest.loc.fileOffset, TOK.unittest_);
			addErrorMessage([keyword.start, keyword.end], KEY, format!MESSAGE(assertCount, maxAsserts));
		}

		assertCount = outerCount;
	}

	override void visit(AST.AssertExp exp)
	{
		if (source[exp.loc.fileOffset .. $].startsWith("assert"))
		{
			assertCount++;
		}

		super.visit(exp);
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.array : replicate;

	static string asserts(int count) => "assert(true);\n".replicate(count);

	StaticAnalysisConfig sac = disabledConfig();
	sac.max_asserts_check = Check.enabled;

	assertAnalyzerWarnings(format!q{
		unittest /+
		^^^^^^^^ [warn]: Unittest has 11 asserts; the maximum is 10. +/
		{
			%s
		}
	}(asserts(11)), sac);

	assertAnalyzerWarnings(format!q{
		unittest
		{
			%s
		}
	}(asserts(10)), sac);

	assertAnalyzerWarnings(q{
		unittest
		{
		}
	}c, sac);

	assertAnalyzerWarnings(format!q{
		unittest
		{
			%s
		}

		unittest
		{
			%s
		}
	}(asserts(6), asserts(6)), sac);

	assertAnalyzerWarnings(format!q{
		unittest
		{
			%s
		}
	}("static assert(true);\n".replicate(11)), sac);

	assertAnalyzerWarnings(format!q{
		unittest
		{
			%s
		}
	}("assertThrown(call());\n".replicate(11)), sac);

	assertAnalyzerWarnings(format!q{
		unittest
		{
			%s
		}
	}("assertNotThrown(call());\n".replicate(11)), sac);

	assertAnalyzerWarnings(format!q{
		unittest
		{
			%s
		}
	}("enforce(true);\n".replicate(11)), sac);

	assertAnalyzerWarnings(format!q{
		unittest
		{
			%s
		}
	}("assertEqual(1, 1);\n".replicate(11)), sac);

	assertAnalyzerWarnings(format!q{
		void check()
		{
			%s
		}
	}(asserts(11)), sac);

	assertAnalyzerWarnings(format!q{
		struct Counter
		{
			int value;

			invariant
			{
				%s
			}

			void increment()
			in
			{
				%s
			}
			out
			{
				%s
			}
			do
			{
			}
		}
	}(asserts(11), asserts(11), asserts(11)), sac);

	assertAnalyzerWarnings(format!q{
		void helper()
		{
			%s
		}

		unittest
		{
			helper();
		}
	}(asserts(11)), sac);

	StaticAnalysisConfig lenient = disabledConfig();
	lenient.max_asserts_check = Check.enabled;
	lenient.max_asserts = 20;

	assertAnalyzerWarnings(format!q{
		unittest
		{
			%s
		}
	}(asserts(15)), lenient);

	assertAnalyzerWarnings(format!q{
		unittest /+
		^^^^^^^^ [warn]: Unittest has 11 asserts; the maximum is 10. +/
		{
			foreach (item; items)
			{
				%s
			}
			{
				%s
			}
		}
	}(asserts(6), asserts(5)), sac);

	assertAnalyzerWarnings(format!q{
		unittest /+
		^^^^^^^^ [warn]: Unittest has 11 asserts; the maximum is 10. +/
		{
			%s
			auto check = () { %s };
			auto shortCheck = () => assert(true);
		}
	}(asserts(6), asserts(4)), sac);

	assertAnalyzerWarnings(format!q{
		unittest /+
		^^^^^^^^ [warn]: Unittest has 11 asserts; the maximum is 10. +/
		{
			void helper()
			{
				%s
			}
			%s
		}
	}(asserts(5), asserts(6)), sac);

	assertAnalyzerWarnings(format!q{
		struct Tests
		{
			unittest /+
			^^^^^^^^ [warn]: Unittest has 11 asserts; the maximum is 10. +/
			{
				%1$s
			}
		}

		class Suite
		{
			unittest /+
			^^^^^^^^ [warn]: Unittest has 11 asserts; the maximum is 10. +/
			{
				%1$s
			}
		}

		template Checks(T)
		{
			unittest /+
			^^^^^^^^ [warn]: Unittest has 11 asserts; the maximum is 10. +/
			{
				%1$s
			}
		}
	}(asserts(11)), sac);

	assertAnalyzerWarnings(format!q{
		unittest /+
		^^^^^^^^ [warn]: Unittest has 11 asserts; the maximum is 10. +/
		{
			%s
		}

		unittest /+
		^^^^^^^^ [warn]: Unittest has 12 asserts; the maximum is 10. +/
		{
			%s
		}
	}(asserts(11), asserts(12)), sac);

	StaticAnalysisConfig strict = disabledConfig();
	strict.max_asserts_check = Check.enabled;
	strict.max_asserts = 2;

	assertAnalyzerWarnings(format!q{
		unittest /+
		^^^^^^^^ [warn]: Unittest has 3 asserts; the maximum is 2. +/
		{
			%s
		}
	}(asserts(3)), strict);

	StaticAnalysisConfig sevenMax = disabledConfig();
	sevenMax.max_asserts_check = Check.enabled;
	sevenMax.max_asserts = 7;

	assertAnalyzerWarnings(format!q{
		unittest /+
		^^^^^^^^ [warn]: Unittest has 8 asserts; the maximum is 7. +/
		{
			%s
			struct Local
			{
				unittest
				{
					%s
				}
			}
			%s
		}
	}(asserts(4), asserts(5), asserts(4)), sevenMax);

	StaticAnalysisConfig skippingTests = disabledConfig();
	skippingTests.max_asserts_check = Check.skipTests;

	assertAnalyzerWarnings(format!q{
		unittest /+
		^^^^^^^^ [warn]: Unittest has 11 asserts; the maximum is 10. +/
		{
			%s
		}
	}(asserts(11)), skippingTests);

	StaticAnalysisConfig zeroMax = disabledConfig();
	zeroMax.max_asserts_check = Check.enabled;
	zeroMax.max_asserts = 0;

	assertAnalyzerWarnings(q{
		unittest { void f() in(true) do {} }
		unittest { int f() out(r; r > 0) do { return 1; } }
	}c, zeroMax);

	assertAnalyzerWarnings(q{
		unittest /+
		^^^^^^^^ [warn]: Unittest has 1 asserts; the maximum is 0. +/
		{
			void f() in { assert(true); } do {}
		}
	}c, zeroMax);
}
