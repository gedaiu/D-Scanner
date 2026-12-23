// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.redundant_attributes;

import dscanner.analysis.base;
import dscanner.analysis.source_range : tokenAt;
import dscanner.analysis.helpers;

import dmd.dsymbol;
import std.string : format;

/// Flags repeated visibility attributes.
extern(C++) final class RedundantAttributesCheck(AST) : BaseAnalyzerDmd
{
	mixin AnalyzerInfo!"redundant_attributes_check";
	alias visit = BaseAnalyzerDmd.visit;
	
	Visibility.Kind currVisibility;
	uint currLine;

	extern(D) this(string fileName)
	{
		super(fileName);
	}

	template scopedVisit(NodeType)
	{
		override void visit(NodeType n)
		{
			Visibility.Kind prevVisibility = currVisibility;
			currVisibility = Visibility.Kind.undefined;
			super.visit(n);
			currVisibility = prevVisibility;
		}
	}

	mixin scopedVisit!(AST.StructDeclaration);
	mixin scopedVisit!(AST.ClassDeclaration);
	mixin scopedVisit!(AST.InterfaceDeclaration);
	mixin scopedVisit!(AST.UnionDeclaration);
	mixin scopedVisit!(AST.StaticIfCondition);
	mixin scopedVisit!(AST.StaticIfDeclaration);
	mixin scopedVisit!(AST.TemplateDeclaration);
	mixin scopedVisit!(AST.ConditionalDeclaration);

	override void visit(AST.VisibilityDeclaration vd)
	{
		if (currVisibility == vd.visibility.kind)
		{
			addErrorMessage([vd.loc.fileOffset, tokenAt(source, vd.loc.fileOffset).end], KEY,
			"same visibility attribute used as defined on line %u.".format(currLine));
		}

		Visibility.Kind prevVisibility = currVisibility;
		uint prevLine = currLine;
		currVisibility = vd.visibility.kind;
		currLine = vd.loc.linnum;
		super.visit(vd);
		currVisibility = prevVisibility;
		currLine = prevLine;
	}

	enum string KEY = "dscanner.suspicious.redundant_attributes";
}

version(unittest)
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import std.stdio : stderr;
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	StaticAnalysisConfig sac = disabledConfig();
	sac.redundant_attributes_check = Check.enabled;

	// test labels vs. block attributes
	assertAnalyzerWarnings(q{
class C
{
private:
	private int blah; /+
	^^^^^^^ [warn]: same visibility attribute used as defined on line 4. +/
protected
{
	protected int blah; /+
	^^^^^^^^^ [warn]: same visibility attribute used as defined on line 7. +/
}
	private int blah; /+
	^^^^^^^ [warn]: same visibility attribute used as defined on line 4. +/
}}c, sac);

	// test labels vs. block attributes
	assertAnalyzerWarnings(q{
class C
{
	private:
	private: /+
	^^^^^^^ [warn]: same visibility attribute used as defined on line 4. +/
	public:
		private int a;
		public int b; /+
		^^^^^^ [warn]: same visibility attribute used as defined on line 7. +/
		public /+
		^^^^^^ [warn]: same visibility attribute used as defined on line 7. +/
		{
			int c;
		}
}}c, sac);

	// test scopes
	assertAnalyzerWarnings(q{
class C
{
private:
	private int foo2; /+
	^^^^^^^ [warn]: same visibility attribute used as defined on line 4. +/
	private void foo() /+
	^^^^^^^ [warn]: same visibility attribute used as defined on line 4. +/
	{
		int blah;
	}
}}c, sac);

	// check duplicated visibility attributes
	assertAnalyzerWarnings(q{
class C
{
private:
	public int a;
private: /+
^^^^^^^ [warn]: same visibility attribute used as defined on line 4. +/
}}c, sac);

	// test conditional compilation
	assertAnalyzerWarnings(q{
class C
{
version(unittest)
{
	private:
	private int foo; /+
	^^^^^^^ [warn]: same visibility attribute used as defined on line 6. +/
}
private int foo2;
}}c, sac);

// test scopes
	assertAnalyzerWarnings(q{
class C
{
public:
	static if (1 == 1)
	{
		private int b;
	}
	else
	{
		public int b;
	}
	public int b; /+
	^^^^^^ [warn]: same visibility attribute used as defined on line 4. +/
}}c, sac);
}

// test other attribute (not yet implemented, thus shouldn't trigger warnings)
unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	StaticAnalysisConfig sac = disabledConfig();
	sac.redundant_attributes_check = Check.enabled;

	// test labels vs. block attributes
	assertAnalyzerWarnings(q{
class C
{
@safe:
	@safe void foo();
@system
{
	@system void foo();
}
	@safe void foo();
}}c, sac);


	stderr.writeln("Unittest for RedundantAttributesCheck passed.");
}
