//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.enumarrayliteral;

import dscanner.analysis.base;
import dscanner.analysis.source_range : balancedEnd;

extern (C++) class EnumArrayVisitor(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"enum_array_literal_check";

	private enum KEY = "dscanner.performance.enum_array_literal";

	private bool hasForeignLinkage;

	extern (D) this(string fileName)
	{
		super(fileName);
	}

	override void visit(AST.LinkDeclaration linkDeclaration)
	{
		import dmd.astenums : LINK;

		const wasForeign = hasForeignLinkage;
		hasForeignLinkage = linkDeclaration.linkage != LINK.d;
		super.visit(linkDeclaration);
		hasForeignLinkage = wasForeign;
	}

	override void visit(AST.VarDeclaration vd)
    {
		import dmd.astenums : STC, InitKind;

		string message = "This enum may lead to unnecessary allocation at run-time. Use 'static immutable "
							~ vd.ident.toString().idup() ~ " = [ ...' instead.";

		if (!vd.type && vd._init.kind == InitKind.array && vd.storage_class & STC.manifest)
		{
			auto fileOffset = vd.loc.fileOffset - 5;
			size_t[2] range = [vd._init.loc.fileOffset, balancedEnd(source, vd._init.loc.fileOffset, vd._init.loc.fileOffset)];
			AutoFix[] fixes;

			const isEnumKeyword = source[fileOffset .. fileOffset + 4] == "enum";

			if (isEnumKeyword && isStaticallyInitializable(vd._init.isArrayInitializer))
			{
				// a D array can not be a static member with C++ linkage
				const storage = hasForeignLinkage ? "extern (D) static immutable" : "static immutable";
				fixes = [AutoFix.replacement(fileOffset, fileOffset + 4, storage, "Replace enum with static immutable")];
			}

			addErrorMessage(range, KEY, message, fixes);
		}

		super.visit(vd);
	}

	/// An associative literal or an element built by a call can not always be evaluated at
	/// compile time, which a module level `static immutable` requires
	extern (D) static bool isStaticallyInitializable(AST.ArrayInitializer initializer)
	{
		import dmd.tokens : EXP;
		import std.algorithm : all;

		if (initializer is null)
		{
			return false;
		}

		const hasKeys = !initializer.index[].all!(key => key is null);
		const hasCalls = !initializer.value[].all!((element) {
			auto expression = element.isExpInitializer;
			return expression is null || expression.exp.op != EXP.call;
		});

		return !hasKeys && !hasCalls;
	}
}

unittest
{
	import dscanner.analysis.config : Check, disabledConfig, StaticAnalysisConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, assertAutoFix, withSingleFixesApplied;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.enum_array_literal_check = Check.enabled;

	assertAnalyzerWarningsDMD(q{
		enum x = [1, 2, 3]; /+
		         ^^^^^^^^^ [warn]: This enum may lead to unnecessary allocation at run-time. Use 'static immutable x = [ ...' instead. +/
	}c, sac);

	assertAutoFix(q{
		enum x = [1, 2, 3]; // fix
	}c, q{
		static immutable x = [1, 2, 3]; // fix
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		enum defaults = ["run": 0, "dirty": 1]; /+
		                ^^^^^^^^^^^^^^^^^^^^^^ [warn]: This enum may lead to unnecessary allocation at run-time. Use 'static immutable defaults = [ ...' instead. +/
	}c, sac);

	enum associativeLiteral = q{
		enum defaults = ["run": 0, "dirty": 1];
	};
	assert(withSingleFixesApplied(associativeLiteral, sac) == associativeLiteral);

	enum constructedElements = q{
		enum values = [Value(0), Value(1)];
	};
	assert(withSingleFixesApplied(constructedElements, sac) == constructedElements);

	enum wideSpacing = "enum  values = [1, 2];\n";
	assert(withSingleFixesApplied(wideSpacing, sac) == wideSpacing);

	assertAutoFix(q{
		extern (C++) class Visitor
		{
			enum names = ["first", "second"]; // fix

			extern (D) struct Options
			{
				enum sizes = [1, 2]; // fix
			}
		}
	}c, q{
		extern (C++) class Visitor
		{
			extern (D) static immutable names = ["first", "second"]; // fix

			extern (D) struct Options
			{
				static immutable sizes = [1, 2]; // fix
			}
		}
	}c, sac);

	stderr.writeln("Unittest for EnumArrayLiteralCheck passed.");
}
