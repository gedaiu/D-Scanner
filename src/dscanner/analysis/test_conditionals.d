module dscanner.analysis.test_conditionals;

import dscanner.analysis.base;
import dscanner.analysis.source_range : findToken;
import dscanner.analysis.test_scope : TestScope;
import dmd.tokens : TOK;

/**
 * Checks for `if`, `switch` and `?:` inside tests: `unittest` blocks and trial
 * `it`, `describe` and `describeCredentialsRule` calls. `static if` and `version`
 * are compile-time and never count.
 */
extern (C++) class TestConditionalsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"test_conditionals_check";
	mixin TestScope!AST;

	enum string KEY = "dscanner.style.test_conditionals";
	enum string MESSAGE = "Conditional inside a test; split it into one test per branch.";

	extern (D) this(string fileName)
	{
		super(fileName);
	}

	extern (D) private void reportAt(size_t offset, size_t length)
	{
		if (insideTest)
		{
			addErrorMessage([offset, offset + length], KEY, MESSAGE);
		}
	}

	override void visit(AST.IfStatement stmt)
	{
		reportAt(stmt.loc.fileOffset, "if".length);
		super.visit(stmt);
	}

	override void visit(AST.SwitchStatement stmt)
	{
		const keyword = findToken(source, stmt.loc.fileOffset, TOK.switch_);
		reportAt(keyword.start, keyword.end - keyword.start);
		super.visit(stmt);
	}

	override void visit(AST.CondExp exp)
	{
		reportAt(exp.loc.fileOffset, "?".length);
		super.visit(exp);
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.test_conditionals_check = Check.enabled;

	assertAnalyzerWarnings(q{
		int work(int a)
		{
			if (a) {}
			switch (a) { default: break; }
			return a ? 1 : 2;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void work()
		{
			run("name", { if (a) {} });
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			static if (a) {}
			version (linux) {}
			debug {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			if (a) {} /+
			^^ [warn]: Conditional inside a test; split it into one test per branch. +/
			switch (a) { default: break; } /+
			^^^^^^ [warn]: Conditional inside a test; split it into one test per branch. +/
			auto b = a ? 1 : 2; /+
			           ^ [warn]: Conditional inside a test; split it into one test per branch. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void suite()
		{
			describe("a suite", {
				if (a) {} /+
				^^ [warn]: Conditional inside a test; split it into one test per branch. +/
				it("runs", {
					if (b) {} /+
					^^ [warn]: Conditional inside a test; split it into one test per branch. +/
				});
			});
			describeCredentialsRule("rule", "yes", "maps", "owner", (string type) {
				if (c) {} /+
				^^ [warn]: Conditional inside a test; split it into one test per branch. +/
			});
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void suite()
		{
			describe("a suite", {
				int mockGetter(int id)
				{
					if (id) {}
					return id ? 1 : 2;
				}
			});
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void suite(bool flag)
		{
			it(flag ? "pass" : "pending");
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			static if (a ? b : c) {}
			static foreach (i; 0 .. (a ? 1 : 2)) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			static if (a)
			{
				if (b) {} /+
				^^ [warn]: Conditional inside a test; split it into one test per branch. +/
			}
			version (linux)
			{
				if (c) {} /+
				^^ [warn]: Conditional inside a test; split it into one test per branch. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			final switch (a) { case E.a: break; } /+
			      ^^^^^^ [warn]: Conditional inside a test; split it into one test per branch. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void suite()
		{
			it!(void delegate())("runs", {
				if (a) {} /+
				^^ [warn]: Conditional inside a test; split it into one test per branch. +/
			});
		}
	}c, sac);

	StaticAnalysisConfig skippingTests = disabledConfig();
	skippingTests.test_conditionals_check = Check.skipTests;

	assertAnalyzerWarnings(q{
		unittest
		{
			if (a) {} /+
			^^ [warn]: Conditional inside a test; split it into one test per branch. +/
		}
	}c, skippingTests);
}
