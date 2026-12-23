//          Copyright Brian Schott (Hackerpilot) 2015.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.auto_ref_assignment;

import dscanner.analysis.base;
import dscanner.analysis.source_range : extentOf;

/// Flags assignments to `auto ref` parameters.
extern(C++) final class AutoRefAssignmentCheck(AST) : BaseAnalyzerDmd
{
	mixin AnalyzerInfo!"auto_ref_assignment_check";
	alias visit = BaseAnalyzerDmd.visit;

	mixin scopedVisit!(AST.ClassDeclaration);
	mixin scopedVisit!(AST.StructDeclaration);
	mixin scopedVisit!(AST.FuncDeclaration);
	mixin scopedVisit!(AST.InterfaceDeclaration);
	mixin scopedVisit!(AST.UnionDeclaration);
	mixin scopedVisit!(AST.ScopeStatement);

	///
	extern(D) this(string fileName)
	{
		super(fileName);
	}

	override void visit(AST.TemplateDeclaration td)
	{
		auto autoRefParamsOld = autoRefParams;
		scope (success) autoRefParams = autoRefParamsOld;
		autoRefParams = [];
		auto previousTemplateScope = inTemplateScope;
		inTemplateScope = true;

		super.visit(td);
		
		inTemplateScope = previousTemplateScope;
	}

	override void visit(AST.Parameter p)
	{
		import dmd.astenums : STC;

		if (p.storageClass & STC.auto_ && p.storageClass & STC.ref_ && p.ident)
		{
			autoRefParams ~= p.ident.toString();
		}
	}

	override void visit(AST.AssignExp ae)
	{
		import std.algorithm: canFind;

		auto ie = ae.e1.isIdentifierExp();

		if (ie && inTemplateScope && autoRefParams.canFind(ie.ident.toString()))
		{
			addErrorMessage(extentOf(source, ae), KEY,
				"Assignment to auto-ref function parameter.");
		}
	}

	template scopedVisit(NodeType)
	{
		override void visit(NodeType n)
		{
			auto previousTemplateScope = inTemplateScope;
			inTemplateScope = false;
			super.visit(n);
			inTemplateScope = previousTemplateScope;
		}
	}

private:
	public const(char[])[] autoRefParams;
	public bool inTemplateScope;

	enum KEY = "dscanner.suspicious.object_const";
}

unittest
{
	import std.stdio : stderr;
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.auto_ref_assignment_check = Check.enabled;
	assertAnalyzerWarnings(q{
		int doStuff(T)(auto ref int a)
		{
			a = 10; /+
			^^^^^^ [warn]: Assignment to auto-ref function parameter. +/
		}

		int doStuff(T)(ref int a)
		{
			a = 10;
		}
	}c, sac);
	stderr.writeln("Unittest for AutoRefAssignmentCheck passed.");
}
