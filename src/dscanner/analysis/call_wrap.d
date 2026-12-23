module dscanner.analysis.call_wrap;

import dscanner.analysis.base;

/// Flags wrapped call arguments when the member chain still shares the receiver's line.
extern (C++) final class CallWrapCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"call_wrap_check";

	enum string KEY = "dscanner.style.call_wrap";
	enum string MESSAGE = "Break the line before the member chain instead of inside the call arguments.";
	enum string FIX_NAME = "Move the member chain to its own line";

	immutable int maxLineLength;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, int maxLineLength = 120)
	{
		super(fileName, testCode);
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
			CallLayout(this).rewrapped(receiverExtent, [argumentsStart, argumentsEnd]), FIX_NAME)]);
	}

	private extern (D) static struct CallLayout
	{
		CallWrapCheck analyzer;

		/// The chain and its arguments joined to the receiver line when it fits, otherwise on lines of their own
		string rewrapped(size_t[2] receiver, size_t[2] argumentList)
		{
			import dscanner.analysis.source_range : indentAt, indentUnit, lineEndingOf, lineStartOf;
			import std.string : strip, stripRight;

			const chain = analyzer.source[receiver[1] .. argumentList[0]];
			const arguments = analyzer.source[argumentList[0] + 1 .. argumentList[1] - 1];
			const call = (chain.strip ~ "(" ~ arguments.strip ~ ")").idup;
			const tail = restOfLine(argumentList[1]).stripRight;
			const receiverLine = analyzer.source[lineStartOf(analyzer.source, receiver[0]) .. receiver[1]];

			if (visualLength(receiverLine ~ call ~ tail) <= analyzer.maxLineLength)
			{
				return call;
			}

			const indent = indentAt(analyzer.source, receiver[0]) ~ indentUnit(analyzer.source,
				indentAt(analyzer.source, receiver[0]));
			const lineEnding = lineEndingOf(analyzer.source);

			if (visualLength(indent ~ call ~ tail) <= analyzer.maxLineLength)
			{
				return (lineEnding ~ indent ~ call).idup;
			}

			return (lineEnding ~ indent ~ chain.strip ~ lineEnding ~ indent ~ "(" ~ arguments.strip ~ ")").idup;
		}

		const(char)[] restOfLine(size_t offset)
		{
			size_t end = offset;

			while (end < analyzer.source.length && analyzer.source[end] != '\n' && analyzer.source[end] != '\r')
			{
				end++;
			}

			return analyzer.source[offset .. end];
		}

		/// Line length as long_line counts it: a tab is 4 columns
		static size_t visualLength(const(char)[] line)
		{
			import std.algorithm.searching : count;
			import std.utf : count;

			return line.count + 3 * line.count('\t');
		}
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
