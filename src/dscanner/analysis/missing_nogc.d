module dscanner.analysis.missing_nogc;

import dscanner.analysis.base;
import dmd.astenums : STC;

/// Flags missing `@nogc` outside test helpers and functions with inferred attributes.
extern (C++) final class MissingNogcCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"missing_nogc_check";

	enum string KEY = "dscanner.performance.missing_nogc";
	enum string MESSAGE = "Function `%s` is not `@nogc`; mark it so the compiler rejects hidden allocations.";

	int nogcDepth;
	int inferredDepth;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.StorageClassDeclaration section)
	{
		const isNogc = (section.stc & STC.nogc) != 0;
		nogcDepth += isNogc;
		super.visit(section);
		nogcDepth -= isNogc;
	}

	override void visit(AST.ConditionalDeclaration conditional)
	{
		auto version_ = conditional.condition is null ? null : conditional.condition.isVersionCondition();
		const isTestOnly = version_ !is null && version_.ident !is null && version_.ident.toString() == "unittest";

		if (!isTestOnly)
		{
			super.visit(conditional);
			return;
		}

		if (conditional.elsedecl !is null)
		{
			foreach (declaration; *conditional.elsedecl)
			{
				declaration.accept(this);
		}
			}
	}

	override void visit(AST.TemplateDeclaration template_)
	{
		inferredDepth++;
		super.visit(template_);
		inferredDepth--;
	}

	override void visit(AST.FuncDeclaration func)
	{
		import std.format : format;

		if (isReported(func))
		{
			addErrorMessage([func.loc.fileOffset, func.loc.fileOffset + func.ident.toString().length], KEY,
				MESSAGE.format(func.ident.toString()));
		}

		inferredDepth++;
		super.visit(func);
		inferredDepth--;
	}

	extern (D) private bool isReported(AST.FuncDeclaration func)
	{
		auto type = func.type is null ? null : func.type.isTypeFunction();
		const isSpecial = func.isFuncLiteralDeclaration() !is null || func.isUnitTestDeclaration() !is null;
		const hasInferredReturn = type is null || type.next is null;
		const isNogc = nogcDepth > 0 || (func.storage_class & STC.nogc) != 0 || type.isNogc;
		return func.fbody !is null && inferredDepth == 0 && !isSpecial && !hasInferredReturn && !isNogc;
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	StaticAnalysisConfig sac = disabledConfig();
	sac.missing_nogc_check = Check.enabled;

	assertAnalyzerWarnings(q{
		int collects(int value) { return value; } /+
		    ^^^^^^^^ [warn]: Function `collects` is not `@nogc`; mark it so the compiler rejects hidden allocations. +/

		int marked(int value) @nogc { return value; }

		@nogc int prefixed(int value) { return value; }

		@nogc
		{
			int grouped(int value) { return value; }
		}

		auto inferred(int value) { return value; }

		T generic(T)(T value) { return value; }

		int declared(int value);

		int outer() @nogc
		{
			int nested() { return 1; }
			return nested();
		}

		struct Point
		{
			int area() const { return 0; } /+
			    ^^^^ [warn]: Function `area` is not `@nogc`; mark it so the compiler rejects hidden allocations. +/
		}

		unittest {}

		version (unittest)
		{
			int testHelper() { return 1; }
		}
		else
		{
			int releaseOnly() { return 1; } /+
			    ^^^^^^^^^^^ [warn]: %s +/
		}

		version (unittest) int inlineTestHelper() { return 1; }

		version (Posix)
		{
			int platform() { return 1; } /+
			    ^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		MissingNogcCheck!ASTCodegen.MESSAGE.format("releaseOnly"),
		MissingNogcCheck!ASTCodegen.MESSAGE.format("platform"),
	), sac);
}
