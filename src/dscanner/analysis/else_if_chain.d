module dscanner.analysis.else_if_chain;

import dscanner.analysis.base;

/// Checks for `if`/`else if` chains whose every branch assigns the same target or returns,
/// which is a function choosing a value
extern (C++) class ElseIfChainCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"else_if_chain_check";

	enum string KEY = "dscanner.style.else_if_chain";
	enum string MESSAGE = "If chain with %s branches only picks a value; extract a function with early returns.";

	immutable int maxElseIf;
	private AST.IfStatement[] elseIfBranches;

	extern (D) this(string fileName, bool skipTests = false, int maxElseIf = 1)
	{
		super(fileName, skipTests);
		this.maxElseIf = maxElseIf;
	}

	override void visit(AST.IfStatement stmt)
	{
		import std.algorithm.searching : canFind;
		import std.format : format;

		const isElseBranch = elseIfBranches.canFind!"a is b"(stmt);
		auto branches = isElseBranch ? null : chainBranches(stmt);
		const elseIfCount = cast(int) branches.length - (lastElse(stmt) is null ? 1 : 2);

		if (elseIfCount > maxElseIf && picksOneValue(branches))
		{
			addErrorMessage([stmt.loc.fileOffset, stmt.loc.fileOffset + "if".length], KEY,
				format!MESSAGE(branches.length));
		}

		elseIfBranches ~= stmt.elsebody is null ? null : stmt.elsebody.isIfStatement();
		super.visit(stmt);
		elseIfBranches = elseIfBranches[0 .. $ - 1];
	}

	/// Bodies of every branch of the chain starting at `stmt`, the final `else` included
	extern (D) private static AST.Statement[] chainBranches(AST.IfStatement stmt)
	{
		AST.Statement[] branches;

		for (auto link = stmt; link !is null; link = link.elsebody ? link.elsebody.isIfStatement() : null)
		{
			branches ~= link.ifbody;
		}

		auto finalElse = lastElse(stmt);
		return finalElse is null ? branches : branches ~ finalElse;
	}

	extern (D) private static AST.Statement lastElse(AST.IfStatement stmt)
	{
		auto link = stmt;

		while (link.elsebody !is null && link.elsebody.isIfStatement() !is null)
		{
			link = link.elsebody.isIfStatement();
		}

		return link.elsebody;
	}

	/// Whether every branch is a lone return, or a lone assignment to one shared target
	extern (D) private static bool picksOneValue(AST.Statement[] branches)
	{
		import std.algorithm.searching : all;

		auto statements = new AST.Statement[branches.length];

		foreach (index, branch; branches)
		{
			statements[index] = loneStatement(branch);
		}

		if (statements.all!(statement => statement !is null && statement.isReturnStatement() !is null))
		{
			return true;
		}

		const target = assignmentTarget(statements[0]);
		return target !is null && statements.all!(statement => assignmentTarget(statement) == target);
	}

	extern (D) private static AST.Statement loneStatement(AST.Statement statement)
	{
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

	extern (D) private static string assignmentTarget(AST.Statement statement)
	{
		auto expression = statement is null ? null : statement.isExpStatement();
		auto assignment = expression is null || expression.exp is null ? null : expression.exp.isAssignExp();
		return assignment is null ? null : assignment.e1.toString().idup;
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
