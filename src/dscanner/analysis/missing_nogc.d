module dscanner.analysis.missing_nogc;

import dscanner.analysis.base;
import dmd.astenums : STC;

/**
 * Checks for functions that are not marked `@nogc`. Templates, nested functions, lambdas and
 * functions with an inferred return type are skipped, because the compiler infers their attributes.
 */
extern (C++) class MissingNogcCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"missing_nogc_check";

	enum string KEY = "dscanner.performance.missing_nogc";
	enum string MESSAGE = "Function `%s` is not `@nogc`; mark it so the compiler rejects hidden allocations.";

	private int nogcDepth;
	private int inferredDepth;

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.StorageClassDeclaration section)
	{
		const isNogc = (section.stc & STC.nogc) != 0;
		nogcDepth += isNogc;
		super.visit(section);
		nogcDepth -= isNogc;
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
			addErrorMessage([func.loc.fileOffset, func.loc.fileOffset + func.ident.toString().length], KEY,
				MESSAGE.format(func.ident.toString()));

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
	}c, sac);
}
