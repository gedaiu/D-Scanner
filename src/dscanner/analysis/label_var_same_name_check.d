// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.label_var_same_name_check;

import std.meta : AliasSeq;
import dscanner.analysis.base;
import dmd.cond : Include;
import std.conv : to;

/// Flags labels that share a name with a variable.
extern (C++) final class LabelVarNameCheck(AST) : BaseAnalyzerDmd
{
	mixin AnalyzerInfo!"label_var_same_name_check";
	alias visit = BaseAnalyzerDmd.visit;

	static foreach (NodeType; AliasSeq!(
		AST.Module, AST.IfStatement, AST.WithStatement, AST.WhileStatement, AST.DoStatement,
		AST.ForStatement, AST.CaseStatement, AST.ForeachStatement, AST.ForeachRangeStatement,
		AST.ScopeStatement, AST.FuncAliasDeclaration, AST.CtorDeclaration, AST.DtorDeclaration,
		AST.InvariantDeclaration))
	{
		override void visit(NodeType n)
		{
			scopes.pushScope();
			super.visit(n);
			scopes.popScope();
		}
	}

	static foreach (NodeType; AliasSeq!(
		AST.FuncDeclaration, AST.TemplateDeclaration, AST.FuncLiteralDeclaration))
	{
		override void visit(NodeType n)
		{
			visitFunctionScope(n);
		}
	}

	static foreach (NodeType; AliasSeq!(
		AST.ClassDeclaration, AST.StructDeclaration, AST.InterfaceDeclaration, AST.UnionDeclaration))
	{
		override void visit(NodeType n)
		{
			scopes.pushScope();
			aggregatePath.pushAggregateName(to!string(n.ident.toString()), n.loc.linnum, n.loc.charnum);
			super.visit(n);
			scopes.popScope();
			aggregatePath.popAggregateName();
		}
	}

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName);
	}

	override void visit(AST.VarDeclaration vd)
	{
		import dmd.astenums : STC;

		// libdparse never saw manifest constants (`enum x = 1;`) as variables
		const isManifest = (vd.storage_class & STC.manifest) != 0;

		if (!(vd.storage_class & STC.scope_) && !isManifest && !nesting.isInLocalFunction)
		{
			auto declarationSite = Thing(to!string(vd.ident.toChars()), vd.loc.linnum, vd.loc.charnum,
				isVar: true, offset: vd.loc.fileOffset);
			DuplicateDeclaration(this).duplicateCheck(declarationSite);
		}

		super.visit(vd);
	}

	override void visit(AST.LabelStatement ls)
	{
		auto declarationSite = Thing(to!string(ls.ident.toChars()), ls.loc.linnum, ls.loc.charnum,
			offset: ls.loc.fileOffset);
		DuplicateDeclaration(this).duplicateCheck(declarationSite);
		super.visit(ls);
	}

	override void visit(AST.ConditionalDeclaration conditionalDeclaration)
	{
		import dmd.root.array : peekSlice;

		conditionalDeclaration.condition.accept(this);

		// only the branches of an if/else are alternatives; a lone branch shares the outer scope
		const hasAlternatives = conditionalDeclaration.elsedecl !is null;

		if (hasAlternatives)
		{
			++conditionalDepth;
		}

		foreach (decl; conditionalDeclaration.decl.peekSlice())
		{
			decl.accept(this);
		}

		foreach (decl; conditionalDeclaration.elsedecl.peekSlice())
		{
			decl.accept(this);
		}

		if (hasAlternatives)
		{
			--conditionalDepth;
		}
	}

	override void visit(AST.ConditionalStatement conditionalStatement)
	{
		conditionalStatement.condition.accept(this);

		if (conditionalStatement.condition.isVersionCondition)
		{
			++conditionalDepth;
		}

		void visitBranch(AST.Statement branch, scope void delegate(AST.Statement) visitBody)
		{
			if (!branch)
			{
				return;
			}

			visitBody(branch);
		}

		void scopedBranch(AST.Statement branch)
		{
			scopes.pushScope();
			branch.accept(this);
			scopes.popScope();
		}

		void sharedBranch(AST.Statement branch)
		{
			branch.accept(this);
		}

		visitBranch(conditionalStatement.ifbody, conditionalStatement.elsebody ? &scopedBranch : &sharedBranch);
		visitBranch(conditionalStatement.elsebody,
			conditionalStatement.condition.inc == Include.no ? &scopedBranch : &sharedBranch);

		if (conditionalStatement.condition.isVersionCondition)
		{
			--conditionalDepth;
		}
	}

	override void visit(AST.AnonDeclaration ad)
	{
		scopes.pushScope();
		aggregatePath.pushAggregateName("", ad.loc.linnum, ad.loc.charnum);
		super.visit(ad);
		scopes.popScope();
		aggregatePath.popAggregateName();
	}

	override void visit(AST.UnitTestDeclaration unitTestDecl)
	{
		if (testCode == TestCode.skip)
		{
			return;
		}

		visitFunctionScope(unitTestDecl);
	}

private:
	public int conditionalDepth;
	enum string KEY = "dscanner.suspicious.label_var_same_name";

	extern (D) void visitFunctionScope(Node)(Node node)
	{
		auto oldIsInFunction = nesting.isInFunction;
		scope (success) nesting.isInFunction = oldIsInFunction;
		auto oldIsInLocalFunction = nesting.isInLocalFunction;
		scope (success) nesting.isInLocalFunction = oldIsInLocalFunction;

		scopes.pushScope();

		nesting.isInLocalFunction |= nesting.isInFunction;
		nesting.isInFunction = true;
		super.visit(node);
		scopes.popScope();
	}

	extern (D) static struct Thing
	{
		string name;
		size_t line;
		size_t column;
		bool isVar;
		size_t offset;
	}

	extern (D) static struct AggregatePath
	{
		Thing[] parentAggregates;
		string parentAggregateText;

		void pushAggregateName(string name, size_t line, size_t column)
		{
			parentAggregates ~= Thing(name, line, column);
			updateAggregateText();
		}

		void popAggregateName()
		{
			parentAggregates.length -= 1;
			updateAggregateText();
		}

		void updateAggregateText()
		{
			import std.array : join;

			if (parentAggregates.length)
			{
				auto names = new string[parentAggregates.length];

				foreach (index, aggregate; parentAggregates)
				{
					names[index] = aggregate.name;
				}

				parentAggregateText = names.join(".") ~ ".";
			}
			else
				parentAggregateText = "";
		}
	}

	public AggregatePath aggregatePath;

	extern (D) static struct DeclarationScopes
	{
		Thing[string][] stack;

		ref currentScope() @property
		{
			return stack[$ - 1];
		}

		void pushScope()
		{
			stack.length++;
		}

		void popScope()
		{
			stack.length--;
		}
	}

	public DeclarationScopes scopes;

	static struct FunctionNesting
	{
		bool isInFunction;
		bool isInLocalFunction;
	}

	public FunctionNesting nesting;

	extern (D) static struct DuplicateDeclaration
	{
		LabelVarNameCheck analyzer;

		void duplicateCheck(const Thing id)
		{
			import std.range : retro;

			size_t i;

			foreach (s; retro(analyzer.scopes.stack))
			{
				string fqn = analyzer.aggregatePath.parentAggregateText ~ id.name;
				const(Thing)* declarationSite = fqn in s;

				if (declarationSite is null)
				{
					analyzer.scopes.currentScope[fqn] = Thing(fqn, id.line, id.column, id.isVar);
				}
				else if (i != 0 || analyzer.conditionalDepth == 0)
				{
					immutable thisKind = id.isVar ? "Variable" : "Label";
					immutable otherKind = declarationSite.isVar ? "variable" : "label";
					auto msg = thisKind ~ " \"" ~ fqn ~ "\" has the same name as a "
						~ otherKind ~ " defined on line " ~ to!string(declarationSite.line) ~ ".";
					analyzer.addErrorMessage([id.offset, id.offset + id.name.length], KEY, msg);
				}

				++i;
			}
		}
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.label_var_same_name_check = Check.enabled;
	assertAnalyzerWarnings(q{
unittest
{
blah:
	int blah; /+
	    ^^^^ [warn]: Variable "blah" has the same name as a label defined on line 4. +/
}
int blah;
unittest
{
	static if (stuff)
		int a;
	int a; /+
	    ^ [warn]: Variable "a" has the same name as a variable defined on line 12. +/
}

unittest
{
	static if (stuff)
		int a = 10;
	else
		int a = 20;
}

unittest
{
	static if (stuff)
		int a = 10;
	else
		int a = 20;
	int a; /+
	    ^ [warn]: Variable "a" has the same name as a variable defined on line 30. +/
}
template T(stuff)
{
	int b;
}

void main(string[] args)
{
	for (int a = 0; a < 10; a++)
		things(a);

	for (int a = 0; a < 10; a++)
		things(a);
	int b;
}

unittest
{
	version (Windows)
		int c = 10;
	else
		int c = 20;
	int c; /+
	    ^ [warn]: Variable "c" has the same name as a variable defined on line 54. +/
}

unittest
{
	version(LittleEndian) { enum string NAME = "UTF-16LE"; }
	else version(BigEndian)    { enum string NAME = "UTF-16BE"; }
}

unittest
{
	int a;
	struct A {int a;}
}

unittest
{
	int a;
	struct A { struct A {int a;}}
}

unittest
{
	int a;
	class A { class A {int a;}}
}

unittest
{
	int a;
	interface A { interface A {int a;}}
}

unittest
{
	interface A
	{
		int a;
		int a; /+
		    ^ [warn]: Variable "A.a" has the same name as a variable defined on line 93. +/
	}
}

unittest
{
	int aa;
	struct a { int a; }
}

static if (size_t.sizeof == 4)
{
	enum entries = 1;
}

static if (size_t.sizeof == 8)
{
	enum entries = 2;
}

unittest
{
	switch (1) {
	case 1:
		int x, c1;
		break;
	case 2:
		int x, c2;
		break;
	default:
		int x, def;
		break;
	}
}

}c, sac);

	// module level conditional declarations
	assertAnalyzerWarnings(q{
version (Windows)
	int a;
else
	int a;
version (Posix)
{
	int b;
}
int b; /+
    ^ [warn]: Variable "b" has the same name as a variable defined on line 8. +/
}c, sac);
	stderr.writeln("Unittest for LabelVarNameCheck passed.");
}
