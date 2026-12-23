//          Copyright Brian Schott (Hackerpilot) 2014-2015.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)
module dscanner.analysis.unused_variable;

import std.meta : AliasSeq;
import dscanner.analysis.base;
import std.algorithm : canFind, endsWith;

// TODO: many similarities to unused_param.d, maybe refactor into a common base class

/// Flags unused variable declarations.
extern (C++) final class UnusedVariableCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"unused_variable_check";

	private enum KEY = "dscanner.suspicious.unused_variable";
	private enum MSG = "Variable %s is never used.";

	private static struct VarInfo
	{
		string name;
		size_t[2] range;
		bool isUsed = false;
	}

	private alias VarSet = VarInfo[string];

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
		scopes.pushScope();
	}

	override void visit(AST.FuncDeclaration funcDeclaration)
	{
		auto oldInFunction = context.inFunction;
		context.inFunction = true;
		super.visit(funcDeclaration);
		context.inFunction = oldInFunction;
	}

	static foreach (NodeType; AliasSeq!(
		AST.ClassDeclaration, AST.StructDeclaration, AST.UnionDeclaration))
	{
		override void visit(NodeType node)
		{
			auto oldInFunction = context.inFunction;
			auto oldInAggregate = context.inAggregate;
			context.inFunction = false;
			context.inAggregate = true;
			super.visit(node);
			context.inFunction = oldInFunction;
			context.inAggregate = oldInAggregate;
		}
	}



	static foreach (NodeType; AliasSeq!(
		AST.ConditionalDeclaration, AST.ConditionalStatement))
	{
		override void visit(NodeType node)
		{
			auto previousScopePolicy = context.shouldPushScope;
			context.shouldPushScope = false;
			super.visit(node);
			context.shouldPushScope = previousScopePolicy;
		}
	}



	override void visit(AST.CompoundStatement compoundStatement)
	{
		if (context.shouldPushScope)
		{
			scopes.pushScope();
		}

		super.visit(compoundStatement);

		if (context.shouldPushScope)
		{
			reportUnused(scopes.currentScope, KEY, MSG);
			scopes.popScope();
		}
	}

	override void visit(AST.VarDeclaration varDeclaration)
	{
		super.visit(varDeclaration);
		recordDeclaration(varDeclaration);
	}

	private void recordDeclaration(AST.Dsymbol declaration)
	{
		if (!declaration.ident)
		{
			return;
		}

		string varName = cast(string) declaration.ident.toString();
		bool isAggregateField = context.inAggregate && !context.inFunction;
		bool ignore = isAggregateField || context.shouldIgnoreDecls || isPlaceholderName(varName);
		scopes.currentScope[varName] = VarInfo(varName, identifierRange(declaration.loc.fileOffset, varName), ignore);
	}

	override void visit(AST.TypeAArray typeAArray)
	{
		import std.array : split;

		super.visit(typeAArray);

		string assocArrayStr = cast(string) typeAArray.toString();

		foreach (key; assocArrayStr.split('['))
		{
			if (key.endsWith(']'))
			{
				scopes.markAsUsed(key.split(']')[0]);
			}
		}
	}

	override void visit(AST.TemplateDeclaration templateDecl)
	{
		super.visit(templateDecl);
		recordDeclaration(templateDecl);
	}

	override void visit(AST.TypeSArray staticArray)
	{
		staticArray.dim.accept(this);
	}

	override void visit(AST.IdentifierExp identifierExp)
	{
		if (identifierExp.ident)
		{
			scopes.markAsUsed(cast(string) identifierExp.ident.toString());
		}

		super.visit(identifierExp);
	}

	static foreach (NodeType; AliasSeq!(
		AST.MixinExp, AST.MixinStatement))
	{
		override void visit(NodeType node)
		{
			context.inMixin = true;
			super.visit(node);
			context.inMixin = false;
		}
	}



	override void visit(AST.StringExp stringExp)
	{
		void markNamesInText(VarSet variables, string text)
		{
			foreach (name; variables.byKey)
			{
				if (text.canFind(name))
				{
					scopes.markAsUsed(name);
				}
			}
		}

		if (!context.inMixin)
		{
			return;
		}

		string str = cast(string) stringExp.toStringz();

		foreach (variables; scopes.usedVars)
		{
			markNamesInText(variables, str);
		}
	}

	override void visit(AST.TraitsExp traitsExp)
	{
		auto oldShouldIgnoreDecls = context.shouldIgnoreDecls;

		context.shouldIgnoreDecls = context.shouldIgnoreDecls || cast(string) traitsExp.ident.toString() == "compiles";

		super.visit(traitsExp);
		context.shouldIgnoreDecls = oldShouldIgnoreDecls;

		visitTypeArguments!(type => scopes.markAsUsed(cast(string) type.toString()))(traitsExp.args);
	}

	override void visit(AST.TypeTypeof typeOf)
	{
		auto oldShouldIgnoreDecls = context.shouldIgnoreDecls;
		context.shouldIgnoreDecls = true;
		super.visit(typeOf);
		context.shouldIgnoreDecls = oldShouldIgnoreDecls;
	}

	override void visit(AST.TemplateInstance templateInstance)
	{
		import dmd.dtemplate : isExpression;

		super.visit(templateInstance);

		if (templateInstance.name)
		{
			scopes.markAsUsed(cast(string) templateInstance.name.toString());
		}

		if (templateInstance.tiargs is null)
		{
			return;
		}

		auto argSlice = (*templateInstance.tiargs).opSlice();

		foreach (argument; argSlice)
		{
			auto expression = argument.isExpression();
			auto identifier = expression is null ? null : expression.isIdentifierExp();

			if (identifier !is null)
			{
				scopes.markAsUsed(cast(string) identifier.ident.toString());
			}
		}

		visitTypeArguments!(type => scopes.markAsUsed(cast(string) type.ident.toString()))(templateInstance.tiargs);
	}

	private static struct DeclarationContext
	{
		bool inMixin;
		bool shouldIgnoreDecls;
		bool inFunction;
		bool inAggregate;
		bool shouldPushScope = true;
	}

	DeclarationContext context;

	private extern (D) static struct VariableScopes
	{
		VarSet[] usedVars;

		void markAsUsed(string varName)
		{
			import std.range : retro;

			foreach (funcScope; usedVars.retro())
			{
				if (varName in funcScope)
				{
					funcScope[varName].isUsed = true;
					break;
				}
			}
		}

		@property ref VarSet currentScope()
		{
			return usedVars[$ - 1];
		}

		void pushScope()
		{
			// GDC 12 needs an initialized associative array before appending the scope.
			VarSet newScope;
			newScope["test"] = VarInfo("test", [0, 0]);
			usedVars ~= newScope;
			currentScope.remove("test");
		}

		void popScope()
		{
			usedVars.length--;
		}
	}

	VariableScopes scopes;
}

@system unittest
{
	import std.stdio : stderr;
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.unused_variable_check = Check.enabled;

	assertAnalyzerWarningsDMD(q{

	// Issue 274
	unittest
	{
		size_t byteIndex = 0;
		*(cast(FieldType*)(retVal.ptr + byteIndex)) = item;
	}

	unittest
	{
		int a; /+
		    ^ [warn]: Variable a is never used. +/
	}

	// Issue 380
	int templatedEnum()
	{
		enum a(T) = T.init;
		return a!int;
	}

	// Issue 380
	int otherTemplatedEnum()
	{
		auto a(T) = T.init; /+
		     ^ [warn]: Variable a is never used. +/
		return 0;
	}

	// Issue 364
	void test364_1()
	{
		enum s = 8;
		immutable t = 2;
		int[s][t] a;
		a[0][0] = 1;
	}

	void test364_2()
	{
		enum s = 8;
		alias a = e!s;
		a = 1;
	}

	void oops ()
	{
		class Identity { int val; }
		Identity v;
		v.val = 0;
	}

	void main()
	{
		const int testValue;
		testValue.writeln;
	}

	// Issue 788
	void traits()
	{
		enum fieldName = "abc";
		__traits(hasMember, S, fieldName);

		__traits(compiles, { int i = 2; });
	}

	// segfault with null templateArgumentList
	void nullTest()
	{
		__traits(isPOD);
	}

	void unitthreaded()
	{
		auto testVar = foo.sort!myComp;
		genVar.should == testVar;
	}

	}c, sac);

	assertAnalyzerWarningsDMD(q{
		void testMixinExpression()
		{
			int a;
			mixin("a = 5");
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		bool f()
		{
			static if (is(S == bool) && is(typeof({ T s = "string"; })))
    	    {
    	        return src ? "true" : "false";
    	    }

    	    return false;
		}
	}c, sac);

	stderr.writeln("Unittest for UnusedVariableCheck passed.");

	assertAnalyzerWarningsDMD(q{
		void removeAll(string[] names)
		{
			int value;
			static foreach (member; ["a", "b"])
			{
				{
					mixin("value." ~ member ~ ";");
				}
			}
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		void allocate(size_t dataLength)
		{
			enum headerLength = 4;
			auto bytes = new ubyte[headerLength + dataLength];
			bytes[0] = 1;
		}
	}c, sac);
}
