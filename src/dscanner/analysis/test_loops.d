module dscanner.analysis.test_loops;

import dscanner.analysis.base;
import dscanner.analysis.test_scope : TestScope;
import dmd.tokens : TOK;

/**
 * Checks for loops inside tests: `unittest` blocks and trial `it`, `describe`
 * and `describeCredentialsRule` calls. `static foreach` is compile-time and never counts.
 */
extern (C++) class TestLoopsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"test_loops_check";
	mixin TestScope!AST;

	enum string KEY = "dscanner.style.test_loops";
	enum string MESSAGE = "Loop inside a test; write one test per case or assert on the whole range.";

	extern (D) this(string fileName)
	{
		super(fileName);
	}

	mixin VisitLoop!(AST.ForStatement);
	mixin VisitLoop!(AST.ForeachStatement);
	mixin VisitLoop!(AST.ForeachRangeStatement);
	mixin VisitLoop!(AST.WhileStatement);
	mixin VisitLoop!(AST.DoStatement);

	extern (D) private static string keywordOf(AST.ForStatement) => "for";

	extern (D) private static string keywordOf(AST.WhileStatement) => "while";

	extern (D) private static string keywordOf(AST.DoStatement) => "do";

	extern (D) private static string keywordOf(AST.ForeachStatement stmt) => foreachKeyword(stmt.op);

	extern (D) private static string keywordOf(AST.ForeachRangeStatement stmt) => foreachKeyword(stmt.op);

	extern (D) private static string foreachKeyword(TOK op) => op == TOK.foreach_reverse_ ? "foreach_reverse" : "foreach";

	/// `each` runs its callback once per element, which is a loop under another name
	override void visit(AST.DotTemplateInstanceExp exp)
	{
		import std.string : indexOf;

		if (insideTest && exp.ti.name.toString() == "each")
		{
			const start = exp.e1.loc.fileOffset + (cast(const(char)[]) source[exp.e1.loc.fileOffset .. $]).indexOf("each");
			addErrorMessage([start, start + "each".length], KEY, MESSAGE);
		}

		super.visit(exp);
	}

	private template VisitLoop(NodeType)
	{
		override void visit(NodeType stmt)
		{
			if (insideTest)
			{
				addErrorMessage([stmt.loc.fileOffset, stmt.loc.fileOffset + keywordOf(stmt).length], KEY, MESSAGE);
			}

			super.visit(stmt);
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.test_loops_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void work()
		{
			for (;;) {}
			foreach (a; b) {}
			while (c) {}
			do {} while (d);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void work()
		{
			run("name", { foreach (a; b) {} });
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			static foreach (a; b) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			for (int i = 0; i < 10; i++) {} /+
			^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
			foreach (item; items) {} /+
			^^^^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
			foreach_reverse (item; items) {} /+
			^^^^^^^^^^^^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
			foreach (i; 0 .. n) {} /+
			^^^^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
			while (running) {} /+
			^^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
			do {} while (running); /+
			^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void suite()
		{
			describe("a suite", {
				foreach (a; b) {} /+
				^^^^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
				it("runs", {
					while (c) {} /+
					^^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
				});
			});
			describeCredentialsRule("rule", "yes", "maps", "owner", (string type) {
				for (;;) {} /+
				^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
			});
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			static foreach (i; 0 .. (() { int n; while (n < 2) n++; return n; })()) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void suite()
		{
			it("pending " ~ names.map!(a => a).join);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			static foreach (i; 0 .. 2)
			{
				while (running) {} /+
				^^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void suite()
		{
			it!(void delegate())("runs", {
				foreach (a; b) {} /+
				^^^^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
			});
		}
	}c, sac);

	StaticAnalysisConfig skippingTests = disabledConfig();
	skippingTests.test_loops_check = Check.skipTests;

	assertAnalyzerWarnings(q{
		unittest
		{
			while (running) {} /+
			^^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
		}
	}c, skippingTests);

	assertAnalyzerWarnings(q{
		unittest
		{
			items.each!(item => check(item)); /+
			      ^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void work()
		{
			items.each!(item => check(item));
		}
	}c, sac);
}
