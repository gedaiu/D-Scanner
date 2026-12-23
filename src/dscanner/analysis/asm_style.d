//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.asm_style;

import std.stdio;
import dscanner.analysis.base;
import dscanner.analysis.helpers;
import dmd.tokens;

/// Flags ambiguous assembly expressions. See $(LINK https://issues.dlang.org/show_bug.cgi?id=9738).
extern (C++) final class AsmStyleCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"asm_style_check";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.AsmStatement asmStatement)
	{
		Token* previous;

		for (Token* token = asmStatement.tokens; token !is null; previous = token, token = token.next)
		{
			if (isConfusingStatement(token))
			{
				const start = (previous ? previous : token).loc.fileOffset;
				auto closingBracket = token.next.next;
				addErrorMessage([start, closingBracket.loc.fileOffset + 1], KEY, MESSAGE);
			}
		}
	}

	private bool isConfusingStatement(Token* token)
	{
		if (token.next is null)
		{
			return false;
		}

		if (token.next.next is null)
		{
			return false;
		}

		TOK tok1 = token.value;
		TOK tok2 = token.next.value;
		auto thirdToken = token.next.next;
		TOK tok3 = thirdToken.value;

		if (tok1 == TOK.leftBracket && tok2 == TOK.int32Literal && tok3 == TOK.rightBracket)
		{
			return true;
		}

		return false;
	}

private:
	enum string KEY = "dscanner.confusing.brexp";
	enum string MESSAGE = "This is confusing because it looks like an array index. Rewrite a[1] as [a + 1] to clarify.";
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	StaticAnalysisConfig sac = disabledConfig();
	sac.asm_style_check = Check.enabled;
	assertAnalyzerWarningsDMD(q{
		void testAsm()
		{
			asm
			{
				mov a, someArray[1]; /+
				       ^^^^^^^^^^^^ [warn]: %s +/
				add near ptr [EAX], 3;
			}
		}
	}c.format(
		AsmStyleCheck!ASTCodegen.MESSAGE,
	), sac);

	stderr.writeln("Unittest for AsmStyleCheck passed.");
}
