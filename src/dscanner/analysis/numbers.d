//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.numbers;

import dscanner.analysis.base;
import dmd.tokens : TOK;
import dscanner.analysis.source_range : tokenAt;
import std.conv;
import std.regex;

/// Separates a decimal digit run into groups of 3 and a `0b` binary run into groups of 4, counted from the right
string withDigitGroups(string digits) pure @safe
{
	import std.algorithm.searching : startsWith;

	const isBinary = digits.startsWith("0b");
	const prefix = isBinary ? "0b" : "";
	return prefix ~ groupedFromRight(digits[prefix.length .. $], isBinary ? 4 : 3);
}

private string groupedFromRight(string digits, size_t groupSize) pure @safe
{
	if (digits.length <= groupSize)
	{
		return digits;
	}

	return groupedFromRight(digits[0 .. $ - groupSize], groupSize) ~ "_" ~ digits[$ - groupSize .. $];
}

/// Flags long numeric literals that need digit separators.
extern (C++) final class NumberStyleCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"number_style_check";

	private enum KEY = "dscanner.style.number_literals";
	private enum string MSG = "Use underscores to improve number constant readability.";

	auto badBinaryRegex = ctRegex!(`^0b[01]{9,}`);
	auto badDecimalRegex = ctRegex!(`^\d{5,}`);
	bool[size_t] reportedLiteralStarts;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.IntegerExp intExpr)
	{
		import dscanner.utils : readFile;
		import dmd.errorsink : ErrorSinkNull;
		import dmd.globals : global;
		import dmd.lexer : Lexer;

		auto bytes = readFile(fileName) ~ '\0';
		bytes = bytes[intExpr.loc.fileOffset .. $];

		__gshared ErrorSinkNull errorSinkNull;

		if (!errorSinkNull)
		{
			errorSinkNull = new ErrorSinkNull;
		}

		scope lexer = new Lexer(null, cast(char*) bytes, 0, bytes.length, 0, 0, errorSinkNull, &global.compileEnv);
		auto tokenValue = lexer.nextToken();
		bool isInt = false;

		while (tokenValue != TOK.semicolon && tokenValue != TOK.endOfFile)
		{
			if (NumericLiteral.isIntegerLiteral(tokenValue))
			{
				isInt = true;
				break;
			}

			tokenValue = lexer.nextToken();
		}

		if (!isInt)
		{
			return;
		}

		auto tokenText = to!string(lexer.token.ptr);

		if (matchFirst(tokenText, badDecimalRegex).empty && matchFirst(tokenText, badBinaryRegex).empty)
		{
			return;
		}

		const literalStart = intExpr.loc.fileOffset + (lexer.token.ptr - cast(const(char)*) bytes.ptr);

		if (literalStart in reportedLiteralStarts)
		{
			return;
		}

		reportedLiteralStarts[literalStart] = true;
		const digits = NumericLiteral.leadingDigits(tokenText);
		const isFixable = digits.length < tokenText.length ? tokenText[digits.length] != '_' : true;
		auto fixes = isFixable
			? [AutoFix.replacement([literalStart, literalStart + digits.length],
				withDigitGroups(digits), "Group the digits")]
			: null;
		addErrorMessage([intExpr.loc.fileOffset, tokenAt(source, intExpr.loc.fileOffset).end], KEY, MSG, fixes);
	}

	private extern (D) static struct NumericLiteral
	{
		/// The `0b` binary or decimal digit run that starts a literal, without its suffix
		static string leadingDigits(string literal)
		{
			return matchFirst(literal, ctRegex!`^(0b[01]+|\d+)`)[0];
		}

		static bool isIntegerLiteral(TOK token)
		{
			return token >= TOK.int32Literal && token <= TOK.uns128Literal;
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, assertAutoFix;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.number_style_check = Check.enabled;
	assertAnalyzerWarningsDMD(q{
		void testNumbers()
		{
			int a;
			a = 1; // ok
			a = 10; // ok
			a = 100; // ok
			a = 1000; // ok
			a = 10_00; // ok
			a = 10_000; // ok
			a = 100_000; // ok
			a = 10000; /+
			    ^^^^^ [warn]: Use underscores to improve number constant readability. +/
			a = 100000; /+
			    ^^^^^^ [warn]: Use underscores to improve number constant readability. +/
			a = 1000000; /+
			    ^^^^^^^ [warn]: Use underscores to improve number constant readability. +/
		}
	}c, sac);

	assert(withDigitGroups("10000") == "10_000");
	assert(withDigitGroups("1234567") == "1_234_567");
	assert(withDigitGroups("0b1010101010") == "0b10_1010_1010");

	assertAutoFix(q{
		void testNumbers()
		{
			auto a = 1000000UL; // fix
			auto b = 12345_678;
		}
	}c, q{
		void testNumbers()
		{
			auto a = 1_000_000UL; // fix
			auto b = 12345_678;
		}
	}c, sac);

	assertAutoFix(q{
		void testNumbers()
		{
			check(true, 86400); // fix
		}
	}c, q{
		void testNumbers()
		{
			check(true, 86_400); // fix
		}
	}c, sac);

	stderr.writeln("Unittest for NumberStyleCheck passed.");
}
