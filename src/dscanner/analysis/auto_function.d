//          Copyright Basile Burg 2016.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.auto_function;

import dscanner.analysis.base;
import std.conv : to;
import std.algorithm.searching : canFind;

/// Flags `auto` functions without a return value, including those using `auto` to infer attributes.
extern (C++) final class AutoFunctionChecker(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"auto_function_check";

	private enum string KEY = "dscanner.suspicious.missing_return";
	private enum string MESSAGE = "Auto function without return statement, prefer replacing auto with void";
	private enum string MESSAGE_INSERT = "Auto function without return statement, prefer inserting void to be explicit";

	///
	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.FuncDeclaration d)
	{
		import dmd.astenums : STC;

		if (d.storage_class & STC.disable || d.fbody is null || d.fbody.isReturnStatement())
		{
			return;
		}

		auto oldFoundReturn = evidence.foundReturn;
		scope (success) evidence.foundReturn = oldFoundReturn;
		auto oldFoundFalseAssert = evidence.foundFalseAssert;
		scope (success) evidence.foundFalseAssert = oldFoundFalseAssert;

		evidence.foundReturn = false;
		evidence.foundFalseAssert = false;
		super.visitFuncBody(d);

		if (evidence.foundReturn || evidence.foundFalseAssert)
		{
			return;
		}

		if (d.storage_class & STC.auto_)
		{
			import std.string : lastIndexOf;

			const autoStart = source[0 .. d.loc.fileOffset].lastIndexOf("auto");
			addErrorMessage(
				[autoStart, autoStart + "auto".length], KEY, MESSAGE,
				[
					AutoFix.replacement(autoStart, autoStart + "auto ".length, "", "Replace `auto` with `void`")
						.concat(AutoFix.insertionAt(d.loc.fileOffset, "void "))
				]
			);
			return;
		}

		auto returnType = cast(AST.TypeFunction) d.type;

		if (returnType && returnType.next is null)
		{
			import std.string : stripRight;

			const attributesEnd = source[0 .. d.loc.fileOffset].stripRight.length;
			addErrorMessage(
				[attributesEnd, attributesEnd + 1], KEY, MESSAGE_INSERT,
				[AutoFix.insertionAt(d.loc.fileOffset, "void ")]
			);
		}

	}

	override void visit(AST.ReturnStatement s)
	{
		evidence.foundReturn = true;
	}

	override void visit(AST.AssertExp assertExpr)
	{
		auto ie = assertExpr.e1.isIntegerExp();

		if (ie && ie.getInteger() == 0)
		{
			evidence.foundFalseAssert = true;
		}
	}

	override void visit(AST.MixinStatement mixinStatement)
	{
		auto oldInMixin = evidence.inMixin;
		evidence.inMixin = true;
		super.visit(mixinStatement);
		evidence.inMixin = oldInMixin;
	}

	override void visit(AST.StringExp stringExpr)
	{
		evidence.foundReturnLiteral = evidence.foundReturnLiteral || canFind(stringExpr.toStringz(), "return");

		if (evidence.inMixin)
		{
			evidence.foundReturn = evidence.foundReturn || evidence.foundReturnLiteral;
		}
	}

	override void visit(AST.IdentifierExp ie)
	{
		if (evidence.inMixin)
		{
			evidence.foundReturn = evidence.foundReturn || canFind(evidence.literalsWithReturn,
				to!string(ie.ident.toString()));
		}

		super.visit(ie);
	}

	override void visit(AST.VarDeclaration vd)
	{
		auto oldFoundReturnLiteral = evidence.foundReturnLiteral;
		scope (success) evidence.foundReturnLiteral = oldFoundReturnLiteral;
		evidence.foundFalseAssert = false;
		super.visit(vd);

		if (evidence.foundReturnLiteral)
		{
			evidence.literalsWithReturn ~= to!string(vd.ident.toString());
		}

	}

	private static struct ReturnEvidence
	{
		bool foundReturn;
		bool foundFalseAssert;
		bool inMixin;
		bool foundReturnLiteral;
		string[] literalsWithReturn;
	}

	ReturnEvidence evidence;
}

unittest
{
	import std.stdio : stderr;
	import std.format : format;
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, assertAutoFix;

	StaticAnalysisConfig sac = disabledConfig();
	sac.auto_function_check = Check.enabled;

	string MESSAGE = "Auto function without return statement, prefer replacing auto with void";

	assertAnalyzerWarningsDMD(q{
		auto ref doStuff(){} /+
		^^^^ [warn]: %s +/
		auto doStuff(){} /+
		^^^^ [warn]: %s +/
		@Custom
		auto doStuff(){} /+
		^^^^ [warn]: %s +/
		int doStuff(){auto doStuff(){}} /+
		              ^^^^ [warn]: %s +/
		auto doStuff(){return 0;}
		int doStuff(){/*error but not the aim*/}
	}c.format(MESSAGE, MESSAGE, MESSAGE, MESSAGE), sac);

	assertAnalyzerWarningsDMD(q{
		auto doStuff(){assert(true);} /+
		^^^^ [warn]: %s +/
		auto doStuff(){assert(false);}
	}c.format(MESSAGE), sac);

	assertAnalyzerWarningsDMD(q{
		auto doStuff(){assert(1);} /+
		^^^^ [warn]: %s +/
		auto doStuff(){assert(0);}
	}c.format(MESSAGE), sac);

	assertAnalyzerWarningsDMD(q{
		auto doStuff(){mixin("0+0");} /+
		^^^^ [warn]: %s +/
		auto doStuff(){mixin("return 0;");}
	}c.format(MESSAGE), sac);

	assertAnalyzerWarningsDMD(q{
		auto doStuff(){mixin("0+0");} /+
		^^^^ [warn]: %s +/
		auto doStuff(){mixin("static if (true)" ~ "  return " ~ 0.stringof ~ ";");}
	}c.format(MESSAGE), sac);

	assertAnalyzerWarningsDMD(q{
		auto doStuff(){} /+
		^^^^ [warn]: %s +/
	}c.format(MESSAGE), sac);

	assertAnalyzerWarningsDMD(q{
		auto doStuff(){} /+
		^^^^ [warn]: %s +/
	}c.format(MESSAGE), sac);

	string MESSAGE_INSERT = "Auto function without return statement, prefer inserting void to be explicit";
	assertAnalyzerWarningsDMD(q{
		@property doStuff(){} /+
		         ^ [warn]: %s +/
		@safe doStuff(){} /+
		     ^ [warn]: %s +/
		@safe void doStuff();
	}c.format(MESSAGE_INSERT, MESSAGE_INSERT), sac);

	assertAnalyzerWarningsDMD(q{
		enum _genSave = "return true;";
		auto doStuff(){ mixin(_genSave);}
	}, sac);

	assertAutoFix(q{
		auto ref doStuff(){} // fix
		auto doStuff(){} // fix
		@property doStuff(){} // fix
		@safe doStuff(){} // fix
		@Custom
		auto doStuff(){} // fix
	}c, q{
		ref void doStuff(){} // fix
		void doStuff(){} // fix
		@property void doStuff(){} // fix
		@safe void doStuff(){} // fix
		@Custom
		void doStuff(){} // fix
	}c, sac);

	stderr.writeln("Unittest for AutoFunctionChecker passed.");
}
