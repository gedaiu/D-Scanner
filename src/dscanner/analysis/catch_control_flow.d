module dscanner.analysis.catch_control_flow;

import dscanner.analysis.base;
import dmd.identifier : Identifier;
import dmd.visitor : SemanticTimeTransitiveVisitor;

extern (C++) private final class IdentifierUsage(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	Identifier identifier;
	bool found;

	extern (D) this(Identifier identifier)
	{
		this.identifier = identifier;
	}

	override void visit(AST.IdentifierExp expression)
	{
		found = found || expression.ident is identifier;
		super.visit(expression);
	}
}

/// Checks for catch clauses that swallow the exception or only branch on it
extern (C++) final class CatchControlFlowCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"catch_control_flow_check";

	enum string KEY = "dscanner.style.catch_control_flow";
	enum string SWALLOW_MESSAGE = "Catch swallows the exception.";
	enum string BRANCH_MESSAGE = "Catch branches on the exception; use control flow instead of exceptions.";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.Catch catchClause)
	{

		size_t[2] catchKeyword = [catchClause.loc.fileOffset, catchClause.loc.fileOffset + "catch".length];
		auto statements = CatchBody.statementsOf(catchClause.handler);

		if (CatchBody.swallows(statements, catchClause.ident))
		{
			addErrorMessage(catchKeyword, KEY, SWALLOW_MESSAGE);
		}
		else if (statements.length == 1 && CatchBody.branchesOn(statements[0], catchClause.ident))
		{
			addErrorMessage(catchKeyword, KEY, BRANCH_MESSAGE);
		}

		super.visit(catchClause);
	}

	private extern (D) static struct CatchBody
	{
		static bool swallows(AST.Statement[] statements, Identifier exception)
		{
			foreach (statement; statements)
			{
				if (!isJump(statement) || usesIdentifier(statement, exception))
				{
					return false;
				}
			}

			return true;
		}

		static bool branchesOn(AST.Statement statement, Identifier identifier)
		{
			auto condition = conditionOf(statement);
			return condition !is null && usesIdentifier(condition, identifier);
		}

		static AST.Expression conditionOf(AST.Statement statement)
		{
			if (auto ifStatement = statement.isIfStatement())
			{
				const rethrowsOnBothArms = ifStatement.elsebody !is null
					&& onlyThrows(ifStatement.ifbody) && onlyThrows(ifStatement.elsebody);
				return rethrowsOnBothArms ? null : ifStatement.condition;
			}

			auto switchStatement = statement.isSwitchStatement();

			if (switchStatement is null)
			{
				return null;
			}

			return rethrowsOnEveryArm(switchStatement) ? null : switchStatement.condition;
		}

		static bool rethrowsOnEveryArm(AST.SwitchStatement switchStatement)
		{

			auto arms = statementsOf(switchStatement._body);
			bool hasDefault;

			foreach (arm; arms)
			{
				if (!onlyThrows(armBody(arm)))
				{
					return false;
				}

				hasDefault = hasDefault || arm.isDefaultStatement() !is null;
			}

			return hasDefault;
		}

		static AST.Statement armBody(AST.Statement arm)
		{
			if (auto caseArm = arm.isCaseStatement())
			{
				return caseArm.statement;
			}

			auto defaultArm = arm.isDefaultStatement();
			return defaultArm is null ? arm : defaultArm.statement;
		}

		static bool usesIdentifier(Node)(Node node, Identifier identifier)
		{
			auto usage = new IdentifierUsage!AST(identifier);
			node.accept(usage);
			return usage.found;
		}

		static bool isJump(AST.Statement statement)
			=> statement.isReturnStatement() !is null || statement.isContinueStatement() !is null
				|| statement.isBreakStatement() !is null || statement.isGotoStatement() !is null;

		static bool isEmptyStatement(AST.Statement statement)
		{
			auto expression = statement.isExpStatement();
			return expression !is null && expression.exp is null;
		}

		static AST.Statement[] statementsOf(AST.Statement statement)
		{
			if (auto block = statement.isScopeStatement())
			{
				return statementsOf(block.statement);
			}

			if (isEmptyStatement(statement))
			{
				return [];
			}

			auto compound = statement.isCompoundStatement();

			if (compound is null)
			{
				return [statement];
			}

			AST.Statement[] flattened;

			flattened.reserve(compound.statements.length);

			foreach (nested; compound.statements[])
			{
				flattened ~= statementsOf(nested);
			}

			return flattened;
		}

		static bool onlyThrows(AST.Statement arm)
		{
			auto statements = statementsOf(arm);
			return statements.length == 1 && statements[0].isThrowStatement() !is null;
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.catch_control_flow_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e) {} /+
			^^^^^ [warn]: Catch swallows the exception. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		bool test()
		{
			try
			{
				work();
			}
			catch (Exception e) /+
			^^^^^ [warn]: Catch swallows the exception. +/
			{
				return false;
			}
			return true;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			foreach (item; items)
			{
				try
				{
					work(item);
				}
				catch (Exception e) /+
				^^^^^ [warn]: Catch swallows the exception. +/
				{
					continue;
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			while (running)
			{
				try
				{
					work();
				}
				catch (Exception e) /+
				^^^^^ [warn]: Catch swallows the exception. +/
				{
					break;
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e) /+
			^^^^^ [warn]: Catch swallows the exception. +/
			{
				goto done;
			}
			done:
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception) /+
			^^^^^ [warn]: Catch swallows the exception. +/
			{
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		Exception test()
		{
			try
			{
				work();
			}
			catch (Exception e)
			{
				return e;
			}
			return null;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		string test()
		{
			try
			{
				work();
			}
			catch (Exception e)
			{
				return e.msg;
			}
			return "";
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e)
			{
				throw e;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e)
			{
				throw new WrappedException("failed", e);
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e)
			{
				writeln(e.msg);
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int test()
		{
			try
			{
				work();
			}
			catch (Exception e)
			{
				failures++;
				return 0;
			}
			return 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			finally
			{
				cleanup();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			scope (failure) {}
			scope (failure) return;
			work();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try {}
			catch (Exception e)
			{
				logger.log(e);
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e)
			{
				if (e.msg == "x")
					return;
				cleanup();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e)
			{
				if (condition)
					return;
				else
					cleanup();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e) /+
			^^^^^ [warn]: Catch branches on the exception; use control flow instead of exceptions. +/
			{
				if (e.msg == "x")
					retry();
				else
					giveUp();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (CodedException e) /+
			^^^^^ [warn]: Catch branches on the exception; use control flow instead of exceptions. +/
			{
				switch (e.code)
				{
				case 1:
					retry();
					break;
				default:
					giveUp();
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e) /+
			^^^^^ [warn]: Catch branches on the exception; use control flow instead of exceptions. +/
			{
				if (cast(NotFoundException) e)
					create();
				else
					giveUp();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e)
			{
				switch (mode)
				{
				case 1:
					retry();
					break;
				default:
					giveUp();
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e)
			{
				switch (e.code)
				{
				default:
					giveUp();
				}
				cleanup();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (NotFoundException e)
			{
				create();
			}
			catch (Exception e) /+
			^^^^^ [warn]: Catch swallows the exception. +/
			{
				return;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		Exception test()
		{
			try
			{
				work();
			}
			catch (Exception e)
				return e;
			return null;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				work();
			}
			catch (Exception e) /+
			^^^^^ [warn]: Catch swallows the exception. +/
				return;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try {}
			catch (Exception e)
			{
				if (e.next) throw e.next;
				else throw e;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try {}
			catch (Exception e) /+
			^^^^^ [warn]: Catch swallows the exception. +/
			{
				{
					return;
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try {} catch (Exception e)
			{
				switch (e.msg)
				{
					case "": throw new Exception("empty");
					default: throw e;
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try {} catch (Exception) { ; } /+
			       ^^^^^ [warn]: Catch swallows the exception. +/
		}
	}c, sac);
}
