module dscanner.analysis.else_if_chain;

import dscanner.analysis.base;

/// Flags conditional chains that repeatedly assign the same target or return a value.
extern (C++) final class ElseIfChainCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"else_if_chain_check";

	enum string KEY = "dscanner.style.else_if_chain";
	enum string MESSAGE = "If chain with %s branches only picks a value; extract a function with early returns.";

	immutable int maxElseIf;
	AST.IfStatement[] elseIfBranches;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, int maxElseIf = 1)
	{
		super(fileName, testCode);
		this.maxElseIf = maxElseIf;
	}

	override void visit(AST.IfStatement stmt)
	{
		import std.format : format;

		const isElseBranch = isElseIfBranch(stmt);
		auto branches = isElseBranch ? null : BranchChain.chainBranches(stmt);
		const elseIfCount = cast(int) branches.length - (BranchChain.lastElse(stmt) is null ? 1 : 2);

		if (elseIfCount > maxElseIf && BranchChain.picksOneValue(branches))
		{
			addErrorMessage([stmt.loc.fileOffset, stmt.loc.fileOffset + "if".length], KEY,
				format!MESSAGE(branches.length));
		}

		elseIfBranches ~= stmt.elsebody is null ? null : stmt.elsebody.isIfStatement();
		super.visit(stmt);
		elseIfBranches = elseIfBranches[0 .. $ - 1];
	}

	extern (D) private bool isElseIfBranch(AST.IfStatement statement)
	{
		foreach (branch; elseIfBranches)
		{
			if (branch is statement)
			{
				return true;
			}
		}

		return false;
	}

	private extern (D) static struct BranchChain
	{
		/// Bodies of every branch of the chain starting at `stmt`, the final `else` included
		static AST.Statement[] chainBranches(AST.IfStatement stmt)
		{
			import std.array : appender;

			auto branches = appender!(AST.Statement[])();

			for (auto link = stmt; link !is null; link = link.elsebody ? link.elsebody.isIfStatement() : null)
			{
				branches.put(link.ifbody);
			}

			auto finalElse = lastElse(stmt);
			return finalElse is null ? branches.data : branches.data ~ finalElse;
		}

		static AST.Statement lastElse(AST.IfStatement stmt)
		{
			auto link = stmt;

			while (link.elsebody !is null && link.elsebody.isIfStatement() !is null)
			{
				link = link.elsebody.isIfStatement();
			}

			return link.elsebody;
		}

		/// Whether every branch is a lone return, or a lone assignment to one shared target
		static bool picksOneValue(AST.Statement[] branches)
		{

			auto statements = new AST.Statement[branches.length];

			bool allReturn = true;

			foreach (index, branch; branches)
			{
				auto statement = loneStatement(branch);
				statements[index] = statement;
				allReturn = allReturn && statement !is null && statement.isReturnStatement() !is null;
			}

			if (allReturn)
			{
				return true;
			}

			const target = assignmentTarget(statements[0]);

			foreach (statement; statements)
			{
				if (target is null || assignmentTarget(statement) != target)
				{
					return false;
				}
			}

			return true;
		}

		static AST.Statement loneStatement(AST.Statement branch)
		{
			auto statement = branch;

			while (statement !is null)
			{
				if (auto block = statement.isScopeStatement())
				{
					statement = block.statement;
					continue;
				}

				auto compound = statement.isCompoundStatement();

				if (compound is null)
				{
					return statement;
				}

				if (compound.statements.length != 1)
				{
					return null;
				}

				statement = compound.statements[0];
			}

			return null;
		}

		static string assignmentTarget(AST.Statement statement)
		{
			auto expression = statement is null ? null : statement.isExpStatement();
			auto assignment = expression is null || expression.exp is null ? null : expression.exp.isAssignExp();
			return assignment is null ? null : assignment.e1.toString().idup;
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.else_if_chain_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) { x = 1; } else if (b) { x = 2; } else { y = 3; }
			if (a) { x = 1; } else if (b) { x = 2; } else if (c) { y = 3; }
			if (a) { x = 1; } else if (b) { x = 2; call(); } else if (c) { x = 3; }
			if (a) { call(); } else if (b) { call(); } else if (c) { call(); }
			if (a) { x = 1; } else if (b) { x = 2; } else { x = 3; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) { /+
			^^ [warn]: If chain with 4 branches only picks a value; extract a function with early returns. +/
				tool.inputSchema = 1;
			} else if (b) {
				tool.inputSchema = 2;
			} else if (c) {
				tool.inputSchema = 3;
			} else {
				tool.inputSchema = 4;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int test()
		{
			if (a) /+
			^^ [warn]: If chain with 3 branches only picks a value; extract a function with early returns. +/
				return 1;
			else if (b)
				return 2;
			else if (c)
				return 3;
			return 0;
		}
	}c, sac);

	sac.max_else_if = 2;
	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) x = 1; else if (b) x = 2; else if (c) x = 3; else x = 4;
		}
	}c, sac);
}
