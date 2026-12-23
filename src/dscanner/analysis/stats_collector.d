//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.stats_collector;

import dscanner.analysis.base;

/// Counts declarations and statements encountered during traversal.
extern (C++) final class StatsCollector(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"stats_collector";

	extern (D) this(string fileName = "", TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.InterfaceDeclaration interfaceDecl)
	{
		counts.interfaceCount++;
		super.visit(interfaceDecl);
	}

	override void visit(AST.ClassDeclaration classDecl)
	{
		counts.classCount++;
		super.visit(classDecl);
	}

	override void visit(AST.FuncDeclaration funcDecl)
	{
		counts.functionCount++;
		super.visit(funcDecl);
	}

	override void visit(AST.TemplateDeclaration templateDecl)
	{
		counts.templateCount++;
		super.visit(templateDecl);
	}

	override void visit(AST.StructDeclaration structDecl)
	{
		counts.structCount++;
		super.visit(structDecl);
	}

	mixin visitStatement!(AST.ErrorStatement);
	mixin visitStatement!(AST.PeelStatement);
	mixin visitStatement!(AST.ScopeStatement);
	mixin visitStatement!(AST.ExpStatement);
	mixin visitStatement!(AST.ReturnStatement);
	mixin visitStatement!(AST.IfStatement);
	mixin visitStatement!(AST.CaseStatement);
	mixin visitStatement!(AST.DefaultStatement);
	mixin visitStatement!(AST.LabelStatement);
	mixin visitStatement!(AST.GotoStatement);
	mixin visitStatement!(AST.GotoDefaultStatement);
	mixin visitStatement!(AST.GotoCaseStatement);
	mixin visitStatement!(AST.BreakStatement);
	mixin visitStatement!(AST.DtorExpStatement);
	mixin visitStatement!(AST.MixinStatement);
	mixin visitStatement!(AST.ForwardingStatement);
	mixin visitStatement!(AST.DoStatement);
	mixin visitStatement!(AST.WhileStatement);
	mixin visitStatement!(AST.ForStatement);
	mixin visitStatement!(AST.ForeachStatement);
	mixin visitStatement!(AST.SwitchStatement);
	mixin visitStatement!(AST.ContinueStatement);
	mixin visitStatement!(AST.WithStatement);
	mixin visitStatement!(AST.TryCatchStatement);
	mixin visitStatement!(AST.ThrowStatement);
	mixin visitStatement!(AST.DebugStatement);
	mixin visitStatement!(AST.TryFinallyStatement);
	mixin visitStatement!(AST.ScopeGuardStatement);
	mixin visitStatement!(AST.SwitchErrorStatement);
	mixin visitStatement!(AST.UnrolledLoopStatement);
	mixin visitStatement!(AST.ForeachRangeStatement);
	mixin visitStatement!(AST.CompoundDeclarationStatement);
	mixin visitStatement!(AST.CompoundAsmStatement);
	mixin visitStatement!(AST.StaticAssertStatement);
	mixin visitStatement!(AST.CaseRangeStatement);
	mixin visitStatement!(AST.SynchronizedStatement);
	mixin visitStatement!(AST.AsmStatement);
	mixin visitStatement!(AST.InlineAsmStatement);
	mixin visitStatement!(AST.GccAsmStatement);
	mixin visitStatement!(AST.ImportStatement);

	private template visitStatement(NodeType)
	{
		override void visit(NodeType node)
		{
			counts.statementCount++;
			super.visit(node);
		}
	}

	private static struct SyntaxCounts
	{
		uint interfaceCount;
		uint classCount;
		uint functionCount;
		uint templateCount;
		uint structCount;
		uint statementCount;
		// TODO: Count lines of code
		uint lineOfCodeCount;
		// TODO: Count undocumented public symbols
		uint undocumentedPublicSymbols;
	}

	SyntaxCounts counts;
}

unittest
{
	import dscanner.analysis.helpers : removeTestFile, writeTestSource;
	import std.stdio : stderr;
	import dscanner.analysis.rundmd : parseDmdModule;
	import dmd.astcodegen : ASTCodegen;

	auto collectStats(string code)
	{
		const testFileName = writeTestSource(code);
		scope (exit) removeTestFile(testFileName);
		auto dmdModule = parseDmdModule(testFileName, code);
		auto collector = new StatsCollector!ASTCodegen();
		dmdModule.accept(collector);
		return collector;
	}

	auto collector = collectStats(q{
		interface I {}
		class C {}
		void f() {}
		template T() {}
		struct S {}

		void funcWithStatements()
		{
			int a = 1;
			if (a == 1)
				a = 2;
			a++;
		}
	}c);

	assert(collector.counts.interfaceCount == 1);
	assert(collector.counts.classCount == 1);
	assert(collector.counts.functionCount == 2);
	assert(collector.counts.templateCount == 1);
	assert(collector.counts.structCount == 1);
	assert(collector.counts.statementCount == 4);

	stderr.writeln("Unittest for StatsCollector passed.");
}
