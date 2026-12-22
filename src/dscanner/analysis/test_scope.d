module dscanner.analysis.test_scope;

/// Calls whose delegate arguments are tests in the trial framework
immutable string[] testCallNames = ["it", "describe", "describeCredentialsRule"];

/**
 * Tracks whether the visitor is inside a test: a `unittest` block or a function
 * literal passed to a trial test call. Compile-time headers of `static if` and
 * `static foreach` are never part of a test, and `static foreach` loop nodes are
 * not visited, only their bodies.
 */
mixin template TestScope(AST)
{
	private int testDepth;

	extern (D) private bool insideTest() const => testDepth > 0;

	extern (D) private void outsideTest(AST.Expression exp)
	{
		const outerDepth = testDepth;
		testDepth = 0;
		exp.accept(this);
		testDepth = outerDepth;
	}

	extern (D) private static const(char)[] calleeName(AST.Expression callee)
	{
		if (auto identifier = callee.isIdentifierExp())
		{
			return identifier.ident.toString();
		}

		auto scopeExp = callee.isScopeExp();
		auto instance = scopeExp is null ? null : scopeExp.sds.isTemplateInstance();
		return instance is null ? null : instance.name.toString();
	}

	override void visit(AST.UnitTestDeclaration unitTest)
	{
		testDepth++;
		super.visit(unitTest);
		testDepth--;
	}

	/// A named function declared inside a test is a helper, like a mock, not a test branch
	override void visit(AST.FuncDeclaration func)
	{
		const isHelper = func.isFuncLiteralDeclaration() is null && func.isUnitTestDeclaration() is null;
		const outerDepth = testDepth;
		testDepth = isHelper ? 0 : testDepth;
		super.visit(func);
		testDepth = outerDepth;
	}

	override void visit(AST.CallExp call)
	{
		import dscanner.analysis.test_scope : testCallNames;
		import std.algorithm.iteration : filter;
		import std.algorithm.searching : canFind;

		if (!testCallNames.canFind(calleeName(call.e1)))
		{
			return super.visit(call);
		}

		call.e1.accept(this);

		if (call.arguments is null)
		{
			return;
		}

		foreach (argument; (*call.arguments)[].filter!(a => a !is null))
		{
			const isTestBody = argument.isFuncExp() !is null;
			testDepth += isTestBody;
			argument.accept(this);
			testDepth -= isTestBody;
		}
	}

	override void visit(AST.StaticIfCondition condition)
	{
		outsideTest(condition.exp);
	}

	override void visit(AST.StaticForeachStatement stmt)
	{
		if (auto aggregate = stmt.sfe.aggrfe)
		{
			outsideTest(aggregate.aggr);
			aggregate._body.accept(this);
		}

		if (auto range = stmt.sfe.rangefe)
		{
			outsideTest(range.lwr);
			outsideTest(range.upr);
			range._body.accept(this);
		}
	}
}
