module dscanner.analysis.max_boolean_operators;

import dscanner.analysis.base;
import dscanner.analysis.source_range : SourceToken, tokenAfter, tokensFrom;
import dmd.tokens : TOK;
import dmd.visitor;
import dmd.visitor.transitive;
import std.format : format;

/// Checks for conditions containing more than a configurable number of `&&` and `||` operators
extern (C++) class MaxBooleanOperatorsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"max_boolean_operators_check";

	enum string KEY = "dscanner.style.max_boolean_operators";
	enum string MESSAGE = "Condition has %s boolean operators; the maximum is %s.";

	immutable int maxOperators;
	private SourceToken[] allTokens;

	extern (D) this(string fileName, bool skipTests = false, int maxOperators = 2)
	{
		super(fileName, skipTests);
		this.maxOperators = maxOperators;
	}

	mixin VisitKeywordCondition!(AST.IfStatement);
	mixin VisitKeywordCondition!(AST.WhileStatement);

	private template VisitKeywordCondition(NodeType)
	{
		override void visit(NodeType stmt)
		{
			const openingParenthesis = tokenAfter(source, stmt.loc.fileOffset).start;
			reportIfTooMany(operatorsIn(stmt.condition), parenthesizedRange(source, openingParenthesis));
			super.visit(stmt);
		}
	}

	override void visit(AST.DoStatement stmt)
	{
		const openingParenthesis = lastParenthesisOpeningBefore(source, stmt.loc.fileOffset, stmt.endloc.fileOffset);
		reportIfTooMany(operatorsIn(stmt.condition), parenthesizedRange(source, openingParenthesis));
		super.visit(stmt);
	}

	override void visit(AST.ForStatement stmt)
	{
		if (stmt.condition !is null)
		{
			auto tokens = tokensPast(source, tokenAfter(source, stmt.loc.fileOffset).start);
			conditionRange(tokens, TOK.semicolon);
			tokens.popFront();
			reportIfTooMany(operatorsIn(stmt.condition), conditionRange(tokens, TOK.semicolon));
		}

		super.visit(stmt);
	}

	override void visit(AST.CondExp exp)
	{
		auto operators = operatorsIn(exp.econd);
		auto tokens = tokensFrom(source, conditionStart(sourceTokens, operators.leftmostOffset, exp.loc.fileOffset, source));
		reportIfTooMany(operators, conditionRange(tokens, TOK.question));
		super.visit(exp);
	}

	extern (D) private SourceToken[] sourceTokens()
	{
		import std.array : array;

		if (allTokens.length == 0)
		{
			allTokens = tokensFrom(source, 0).array;
		}

		return allTokens;
	}

	extern (D) private auto operatorsIn(AST.Expression condition)
	{
		auto counter = new BooleanOperatorCounter!AST;
		counter.leftmostOffset = condition.loc.fileOffset;
		condition.accept(counter);
		return counter;
	}

	extern (D) private void reportIfTooMany(BooleanOperatorCounter!AST operators, size_t[2] range)
	{
		if (operators.count > maxOperators)
		{
			addErrorMessage(range, KEY, format!MESSAGE(operators.count, maxOperators));
		}
	}
}

extern (C++) private class BooleanOperatorCounter(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;
	import std.algorithm.comparison : min;

	int count;
	size_t leftmostOffset = size_t.max;

	override void visit(AST.Expression exp)
	{
		leftmostOffset = min(leftmostOffset, exp.loc.fileOffset);
		super.visit(exp);
	}

	override void visit(AST.FuncExp exp)
	{
		visit(cast(AST.Expression) exp);
	}

	override void visit(AST.UnaExp exp)
	{
		leftmostOffset = min(leftmostOffset, exp.loc.fileOffset);
		super.visit(exp);
	}

	override void visit(AST.CastExp exp)
	{
		leftmostOffset = min(leftmostOffset, exp.loc.fileOffset);
		super.visit(exp);
	}

	override void visit(AST.LogicalExp exp)
	{
		count++;
		super.visit(exp);
	}
}

/// Outermost offset at or before `leftmostOffset` where the parentheses are balanced up to `questionOffset`
private size_t conditionStart(const SourceToken[] allTokens, size_t leftmostOffset, size_t questionOffset, const(char)[] source)
{
	import std.algorithm.searching : find;
	import std.range : assumeSorted, retro;

	size_t[] starts = [leftmostOffset];
	auto index = allTokens.assumeSorted!"a.start < b.start".lowerBound(SourceToken(TOK.init, leftmostOffset)).length;

	for (; index > 0 && allTokens[index - 1].value == TOK.leftParenthesis; index--)
	{
		starts ~= allTokens[index - 1].start;
	}

	auto balanced = starts.retro.find!(start => isBalanced(source, start, questionOffset));
	return balanced.empty ? leftmostOffset : balanced.front;
}

private bool isBalanced(const(char)[] source, size_t from, size_t until)
{
	auto tokens = tokensFrom(source, from);
	int depth;

	for (; !tokens.empty && tokens.front.start < until; tokens.popFront())
	{
		depth += nestingChange(tokens.front.value);

		if (depth < 0)
		{
			return false;
		}
	}

	return depth == 0;
}

/// Byte range of the tokens up to, excluding, the first unnested `terminator`
private size_t[2] conditionRange(Tokens)(ref Tokens tokens, TOK terminator)
{
	size_t[2] range = [tokens.front.start, tokens.front.start];
	int depth;

	for (; !tokens.empty; tokens.popFront())
	{
		const token = tokens.front;

		if (depth == 0 && token.value == terminator)
		{
			break;
		}

		depth += nestingChange(token.value);
		range[1] = token.end;
	}

	return range;
}

/// Offset of the `(` matching the last `)` that starts in `[from, until)`
private size_t lastParenthesisOpeningBefore(const(char)[] source, size_t from, size_t until)
{
	auto tokens = tokensFrom(source, from);
	size_t[] openings;
	size_t lastClosedOpening;

	for (; !tokens.empty && tokens.front.start < until; tokens.popFront())
	{
		const token = tokens.front;

		if (token.value == TOK.leftParenthesis)
		{
			openings ~= token.start;
		}

		if (token.value == TOK.rightParenthesis)
		{
			lastClosedOpening = openings[$ - 1];
			openings.length--;
		}
	}

	return lastClosedOpening;
}

/// Tokens following the one that starts at `offset`
private auto tokensPast(const(char)[] source, size_t offset)
{
	auto tokens = tokensFrom(source, offset);
	tokens.popFront();
	return tokens;
}

/// Byte range of the tokens between the `(` at `openingOffset` and its matching `)`
private size_t[2] parenthesizedRange(const(char)[] source, size_t openingOffset)
{
	auto tokens = tokensPast(source, openingOffset);
	return conditionRange(tokens, TOK.rightParenthesis);
}

private int nestingChange(TOK token)
{
	switch (token)
	{
	case TOK.leftParenthesis, TOK.leftBracket, TOK.leftCurly:
		return 1;
	case TOK.rightParenthesis, TOK.rightBracket, TOK.rightCurly:
		return -1;
	default:
		return 0;
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.max_boolean_operators_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b && c && d) {} /+
			    ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			while (a && b && c && d) {} /+
			       ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			do {} while (a && b && c && d); /+
			             ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (int i = 0; a && b && c && d; i++) {} /+
			                ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto result = a && b && c && d ? 1 : 2; /+
			              ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (items.any!(item => item.a && item.b && item.c && item.d)) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto result = (a && b) || c && d ? 1 : 2; /+
			              ^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b && c) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			while (a || b || c) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			do {} while (a && b || c);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (int i = 0; a && b && c; i++) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto result = a && b || c ? 1 : 2;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) {}
			if (a && b) {}
			while (a) {}
			do {} while (a || b);
			for (;a;) {}
			auto result = a ? 1 : 2;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto flag = a && b && c && d && e;
			return a || b || c || d;
			call(a && b && c && d);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			static if (a && b && c && d) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		template Test(T) if (a && b && c && d)
		{}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b && c) {}
			if (d || e || f) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a & b & c & d) {}
			if (a | b | c | d) {}
			while (a & b | c & d) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (!a && !b && !c) {}
			if (!(a && b) && !c) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a == b && c < d && e != f) {}
			if (a <= b || c >= d || e > f) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			while (items.any!(item => item.a && item.b && item.c && item.d)) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (items.any!((item) { return item.a && item.b && item.c && item.d; })) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto result = items.any!(item => item.a && item.b && item.c && item.d) ? 1 : 2;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b && (() => c && d && e && f)()) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b && c) {}
			while (d || e || f) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b || c && d) {} /+
			    ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a || b || c || d) {} /+
			    ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && (b || c) && d) {} /+
			    ^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b && c && d && e && f) {} /+
			    ^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 5 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (!a && !b && !c && !d) {} /+
			    ^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a == b && c < d && e != f && g) {} /+
			    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a & b && c | d && e && f) {} /+
			    ^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			call(a && b && c && d ? 1 : 2); /+
			     ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto result = a && b && c && d ? 1 : 2; /+
			              ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto result = ((a && b) || c && d) ? 1 : 2; /+
			              ^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	// the operators of a ternary count toward the enclosing condition, which is warned about once
	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b ? c || d : e && f) {} /+
			    ^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (items.any!(item => item.a) && b && c && d) {} /+
			    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			do {} while (a && (b || c) && d); /+
			             ^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (;a && b && c && d;) {} /+
			      ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (auto f = () { return x && y; }; a && b && c && d; i++) {} /+
			                                     ^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			while (call(a, b) && c && d && e) { auto lambda = () => a && b && c && d; } /+
			       ^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int f() { return is(int == int) ? 1 : 0; }
	}c, sac);

	assertAnalyzerWarnings(q{
		int f(bool a) { return (/* flag */ a) ? 1 : 0; }
	}c, sac);

	assertAnalyzerWarnings(q{
		int f(bool a, bool b, bool c, bool d)
		{
			return !a && b && c && d ? 1 : 0; /+
			       ^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int f(bool a, bool b, bool c, bool d)
		{
			return !(a && b && c) && d ? 1 : 0; /+
			       ^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int f(bool a, bool b, bool c, bool d)
		{
			return (/* flag */ a && b && c && d) ? 1 : 0; /+
			       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
		int other;
	}c, sac);

	assertAnalyzerWarnings(q{
		int f(int x, bool a, bool b, bool c)
		{
			return cast(bool) x && a && b && c ? 1 : 0; /+
			       ^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
		}
	}c, sac);

	StaticAnalysisConfig strict = disabledConfig();
	strict.max_boolean_operators_check = Check.enabled;
	strict.max_boolean_operators = 0;

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b) {} /+
			    ^^^^^^ [warn]: Condition has 1 boolean operators; the maximum is 0. +/
		}
	}c, strict);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) {}
			while (b == c) {}
		}
	}c, strict);

	StaticAnalysisConfig lenient = disabledConfig();
	lenient.max_boolean_operators_check = Check.enabled;
	lenient.max_boolean_operators = 4;

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b && c && d && e) {}
			while (a || b || c || d || e) {}
		}
	}c, lenient);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a && b && c && d && e && f) {} /+
			    ^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 5 boolean operators; the maximum is 4. +/
		}
	}c, lenient);
}
