module dscanner.analysis.call_wrap;

import dscanner.analysis.base;

/**
 * Checks for a statement call such as `value.should.equal(` whose argument list is wrapped across
 * lines while the member chain stays on the receiver's line. The chain should start its own line
 * instead, with the arguments attached to it, or on their own line when they are too long.
 */
extern (C++) class CallWrapCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"call_wrap_check";

	enum string KEY = "dscanner.style.call_wrap";
	enum string MESSAGE = "Break the line before the member chain instead of inside the call arguments.";
	enum string FIX_NAME = "Move the member chain to its own line";

	immutable int maxLineLength;

	extern (D) this(string fileName, bool skipTests = false, int maxLineLength = 120)
	{
		super(fileName, skipTests);
		this.maxLineLength = maxLineLength;
	}

	override void visit(AST.ExpStatement statement)
	{
		auto call = statement.exp is null ? null : statement.exp.isCallExp();

		if (call !is null)
		{
			checkCall(call);
		}

		super.visit(statement);
	}

	extern (D) private void checkCall(AST.CallExp call)
	{
		import dscanner.analysis.source_range : balancedEnd, extentOf, findToken;
		import dmd.tokens : TOK;
		import std.algorithm.searching : canFind;
		import std.string : strip;

		auto member = call.e1.isDotIdExp();

		if (member is null)
		{
			return;
		}

		AST.Expression receiver = member.e1;

		while (receiver.isDotIdExp() !is null)
		{
			receiver = receiver.isDotIdExp().e1;
		}

		const receiverExtent = extentOf(source, receiver);
		const chainStart = receiverExtent[1];
		const argumentsStart = findToken(source, chainStart, TOK.leftParenthesis).start;
		const argumentsEnd = balancedEnd(source, argumentsStart, argumentsStart);
		const chain = source[chainStart .. argumentsStart];
		const arguments = source[argumentsStart + 1 .. argumentsEnd - 1];
		const isWrappedInsideArguments = arguments.canFind('\n') && !arguments.strip.canFind('\n')
			&& !chain.canFind('\n') && !chain.canFind('!') && !source[receiverExtent[0] .. chainStart].canFind('\n');

		if (!isWrappedInsideArguments)
		{
			return;
		}

		addErrorMessage([chainStart, argumentsEnd], KEY, MESSAGE, [AutoFix.replacement(chainStart, argumentsEnd,
			rewrapped(receiverExtent[0], chainStart, argumentsStart, argumentsEnd), FIX_NAME)]);
	}

	/// The chain and its arguments joined to the receiver line when it fits, otherwise on lines of their own
	extern (D) private string rewrapped(size_t receiverStart, size_t chainStart, size_t argumentsStart,
		size_t argumentsEnd)
	{
		import dscanner.analysis.source_range : indentAt, indentUnit, lineEndingOf, lineStartOf;
		import std.string : strip, stripRight;

		const chain = source[chainStart .. argumentsStart];
		const arguments = source[argumentsStart + 1 .. argumentsEnd - 1];
		const call = (chain.strip ~ "(" ~ arguments.strip ~ ")").idup;
		const tail = restOfLine(argumentsEnd).stripRight;
		const receiverLine = source[lineStartOf(source, receiverStart) .. chainStart];

		if (visualLength(receiverLine ~ call ~ tail) <= maxLineLength)
		{
			return call;
		}

		const indent = indentAt(source, receiverStart) ~ indentUnit(source, indentAt(source, receiverStart));
		const lineEnding = lineEndingOf(source);

		if (visualLength(indent ~ call ~ tail) <= maxLineLength)
		{
			return (lineEnding ~ indent ~ call).idup;
		}

		return (lineEnding ~ indent ~ chain.strip ~ lineEnding ~ indent ~ "(" ~ arguments.strip ~ ")").idup;
	}

	extern (D) private const(char)[] restOfLine(size_t offset)
	{
		size_t end = offset;

		while (end < source.length && source[end] != '\n' && source[end] != '\r')
		{
			end++;
		}

		return source[offset .. end];
	}

	/// Line length as long_line counts it: a tab is 4 columns
	extern (D) private static size_t visualLength(const(char)[] line)
	{
		import std.algorithm.searching : count;
		import std.utf : count;

		return line.count + 3 * line.count('\t');
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD, assertAutoFix;

	StaticAnalysisConfig sac = disabledConfig();
	sac.call_wrap_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			value.should.equal(1);

			response.bodyJson.should.equal(
				`{"a": 1}`
				.parseJsonString);

			compute(1)
				.should.equal(2);

			compute(1, 2)
				.should.equal
				(expected(1, 2));

			run(
				first,
				second);

			build(
				1).should.equal(2);
		}
	}c, sac);

	StaticAnalysisConfig narrow = sac;
	narrow.max_line_length = 56;

	assertAutoFix(q{
		void test()
		{
			compute(first, second, third).should.equal(
				expected(1, 2)); // fix
		}
	}c, q{
		void test()
		{
			compute(first, second, third)
				.should.equal(expected(1, 2)); // fix
		}
	}c, narrow);

	assertAutoFix(q{
		void test()
		{
			compute(first, second, third).should.equal(
				expected(first, second, third)); // fix
		}
	}c, q{
		void test()
		{
			compute(first, second, third)
				.should.equal
				(expected(first, second, third)); // fix
		}
	}c, narrow);

	assertAutoFix(q{
		void test()
		{
			compute(1).should.equal(
				2); // fix
		}
	}c, q{
		void test()
		{
			compute(1).should.equal(2); // fix
		}
	}c, sac);
}
