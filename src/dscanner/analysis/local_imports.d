//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.local_imports;

import dscanner.analysis.base;
import dscanner.analysis.source_range : qualifiedNameEnd;
import dscanner.analysis.helpers;

/// Flags local imports that bring every symbol into scope. See $(LINK https://issues.dlang.org/show_bug.cgi?id=10378).
extern(C++) final class LocalImportCheck(AST) : BaseAnalyzerDmd
{
	mixin AnalyzerInfo!"local_import_check";
	alias visit = BaseAnalyzerDmd.visit;

	mixin scopedVisit!(AST.FuncDeclaration);
	mixin scopedVisit!(AST.IfStatement);
	mixin scopedVisit!(AST.WhileStatement);
	mixin scopedVisit!(AST.ForStatement);
	mixin scopedVisit!(AST.ForeachStatement);
	mixin scopedVisit!(AST.ClassDeclaration);
	mixin scopedVisit!(AST.StructDeclaration);
	
	extern(D) this(string fileName)
	{
		super(fileName);
		this.localImport = false;
	}

	override void visit(AST.Import i)
	{
		// Look for import foo.bar : x or foo.bar : y = x
		const hasSelection = i.names.length != 0 || i.aliasId;

		if (i.isstatic || !localImport || hasSelection)
		{
			return;
		}

		addErrorMessage([i.loc.fileOffset, qualifiedNameEnd(source, i.loc.fileOffset)], KEY, MESSAGE);
	}

	// Skip unittests for now
	override void visit(AST.UnitTestDeclaration ud)
	{
		return;
	}

private:
	template scopedVisit(NodeType)
	{
		override void visit(NodeType n)
		{
			bool prevState = localImport;
			localImport = true;
			super.visit(n);
			localImport = prevState;
		}
	}

	public bool localImport;
	enum KEY = "dscanner.suspicious.local_imports";
	enum MESSAGE = "Local imports should specify the symbols being imported to avoid hiding local symbols.";
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import std.stdio : stderr;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	StaticAnalysisConfig sac = disabledConfig();
	sac.local_import_check = Check.enabled;

	assertAnalyzerWarningsDMD(q{
		import std.experimental;

		void foo()
		{
			import std.stdio; /+
			       ^^^^^^^^^ [warn]: %s +/
			import std.fish : scales, head;
			import DAGRON = std.experimental.dragon;

			if (1)
			{
				import foo.bar; // [warn]: %s
			}
			else
			{
				import foo.bar; // [warn]: %s
			}

			foreach (i; [1, 2, 3])
			{
				import foo.bar; // [warn]: %s
				import std.stdio : writeln;
			}
		}

		import std.experimental.dragon;
	}c.format(
		LocalImportCheck!ASTCodegen.MESSAGE,
		LocalImportCheck!ASTCodegen.MESSAGE,
		LocalImportCheck!ASTCodegen.MESSAGE,
		LocalImportCheck!ASTCodegen.MESSAGE,
	), sac);

	stderr.writeln("Unittest for LocalImportCheck passed.");
}