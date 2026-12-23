module dscanner.analysis.statement_spacing;

import dscanner.analysis.base;

/// Checks for blank lines around control statements, treating leading comments as part of the statement.
extern (C++) final class StatementSpacingCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"statement_spacing_check";

	enum string KEY = "dscanner.style.statement_spacing";
	enum string MESSAGE = "Separate this statement from the previous one with a blank line.";
	enum string FIX_NAME = "Insert a blank line";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.CompoundStatement compound)
	{
		if (compound.isCompoundDeclarationStatement() is null)
		{
			SiblingStatements(this).checkSiblings(compound.statements);
		}

		super.visit(compound);
	}

	private extern (D) static struct StatementLines
	{
		const(char)[] source;

		/// True when only the statement's own leading keywords, such as `const` or `auto`, come before `start` on its line
		bool startsStatementLine(size_t lineStart, size_t start)
		{
			import dscanner.analysis.source_range : tokensFrom;
			import dmd.tokens : TOK;

			foreach (token; tokensFrom(source, lineStart))
			{
				if (token.start >= start)
				{
					return true;
				}

				if (token.value == TOK.semicolon || token.value == TOK.rightCurly || token.value == TOK.leftCurly)
				{
					return false;
				}
			}

			return true;
		}

		/// The text of the line before the one starting at `lineStart`
		const(char)[] lineAbove(size_t lineStart)
		{
			import dscanner.analysis.source_range : lineStartOf;

			const end = lineStart - 1;
			return source[lineStartOf(source, end) .. end];
		}

		static bool isCommentLine(const(char)[] line)
		{
			import std.algorithm.searching : endsWith, startsWith;
			import std.string : strip;

			const text = line.strip;
			return startsWith(text, "//", "/*", "/+")
				|| text.startsWith("*") || text.startsWith("+") || endsWith(text, "*/", "+/");
		}
	}

	private extern (D) static struct SiblingStatements
	{
		StatementSpacingCheck analyzer;

		void checkSiblings(ref AST.Statements statements)
		{
			AST.Statement previous;

			foreach (statement; statements)
			{
				if (statement is null)
				{
					continue;
				}

				if (previous !is null && (isControl(previous) || isControl(statement)))
				{
					checkGap(statement);
				}

				previous = statement;
			}
		}

		static bool isControl(AST.Statement statement)
		{
			import dmd.astenums : STMT;

			switch (statement.stmt)
			{
			case STMT.If, STMT.For, STMT.Foreach, STMT.ForeachRange, STMT.While, STMT.Do,
				STMT.Switch, STMT.TryCatch, STMT.TryFinally, STMT.With, STMT.Synchronized,
				STMT.Scope, STMT.Conditional, STMT.StaticForeach:
				return true;
			default:
				return false;
			}
		}

		void checkGap(AST.Statement statement)
		{
			import dscanner.analysis.source_range : lineEndingOf, lineStartOf, tokenAt;
			import std.string : strip;

			const start = statement.loc.fileOffset;
			const lineStart = lineStartOf(analyzer.source, start);

			if (analyzer.source[lineStart .. start].strip.length > 0
				&& !StatementLines(analyzer.source).startsStatementLine(lineStart, start))
			{
				return;
			}

			size_t topLine = lineStart;

			while (topLine > 0
				&& StatementLines(analyzer.source).isCommentLine(
				StatementLines(analyzer.source).lineAbove(topLine)))
			{
				topLine = lineStartOf(analyzer.source, topLine - 1);
			}

			if (topLine == 0 || StatementLines(analyzer.source).lineAbove(topLine).strip.length == 0)
			{
				return;
			}

			analyzer.addErrorMessage([start, tokenAt(analyzer.source, start).end], KEY, MESSAGE,
				[AutoFix.insertionAt(topLine, lineEndingOf(analyzer.source), FIX_NAME)]);
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD, assertAutoFix;

	StaticAnalysisConfig sac = disabledConfig();
	sac.statement_spacing_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void grouped()
		{
			int first = 1;
			int second = 2;
			run(first, second);
		}

		void firstInBlock()
		{
			if (true)
			{
				return;
			}
		}

		void spaced()
		{
			const index = 1;

			if (index < 0)
			{
				return;
			}
			else if (index > 2)
			{
				return;
			}

			// the loop explains itself
			foreach (item; 0 .. 2)
			{
				run(item);
			}

			return;
		}

		void oneLine() { int value; if (value) { return; } }
	}c, sac);

	assertAnalyzerWarnings(q{
		void before()
		{
			const index = 1;
			if (index < 0) /+
			^^ [warn]: Separate this statement from the previous one with a blank line. +/
			{
				return;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void after()
		{
			while (true)
			{
				break;
			}
			return; /+
			^^^^^^ [warn]: Separate this statement from the previous one with a blank line. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void blocks()
		{
			if (true) { run(); }
			if (false) { run(); } /+
			^^ [warn]: Separate this statement from the previous one with a blank line. +/
		}
	}c, sac);

	assertAutoFix(q{
		void test()
		{
			const index = 1;
			if (index < 0) { return; } // fix
		}
	}c, q{
		void test()
		{
			const index = 1;

			if (index < 0) { return; } // fix
		}
	}c, sac);

	assertAutoFix(q{
		void test()
		{
			int value;
			// explains the branch
			if (value) { return; } // fix
		}
	}c, q{
		void test()
		{
			int value;

			// explains the branch
			if (value) { return; } // fix
		}
	}c, sac);
}
