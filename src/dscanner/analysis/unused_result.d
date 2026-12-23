//          Copyright Vladimir Panteleev 2020
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)
module dscanner.analysis.unused_result;

import std.meta : AliasSeq;
import dscanner.analysis.base;

/// Flags discarded non-void results unless the caller explicitly uses `cast(void)`.
extern (C++) final class UnusedResultChecker(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"unused_result";

	private enum KEY = "dscanner.suspicious.unused_result";
	private enum string MSG = "Function return value is discarded";

	DiscardedCall[] discardedCalls;

	private static struct DiscardedCall
	{
		string funcName;
		size_t[2] range;
	}

	string[] aggregateStack;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	static foreach (NodeType; AliasSeq!(
		AST.StructDeclaration, AST.ClassDeclaration, AST.InterfaceDeclaration))
	{
		override void visit(NodeType aggregate)
		{
			string name = cast(string) aggregate.ident.toString();
			aggregateStack ~= name;
			super.visit(aggregate);
			aggregateStack.length -= 1;
		}
	}

	override void visit(AST.Module mod)
	{
		super.visit(mod);

		foreach (call; discardedCalls)
		{
			if (call.funcName in functions.nonVoidFuncs && call.funcName !in functions.voidFuncs)
			{
				addErrorMessage(call.range, KEY, MSG);
			}
		}
	}

	override void visit(AST.FuncDeclaration funcDeclaration)
	{
		import dmd.astenums : TY;

		auto typeFunc = funcDeclaration.type.isTypeFunction();

		if (!typeFunc || !typeFunc.next)
		{
			return super.visit(funcDeclaration);
		}

		const name = DiscardedCalls(this).buildFullyQualifiedName(cast(string) funcDeclaration.ident.toString());

		if (typeFunc.next.ty == TY.Tvoid)
		{
			functions.voidFuncs[name] = true;
			return super.visit(funcDeclaration);
		}

		auto identifier = typeFunc.next.isTypeIdentifier();

		if (typeFunc.next.ty != TY.Tnoreturn && (!identifier || identifier.ident.toString() != "noreturn"))
		{
			functions.nonVoidFuncs[name] = true;
		}

		super.visit(funcDeclaration);
	}

	override void visit(AST.AliasDeclaration aliasDecl)
	{
		import std.algorithm : canFind, endsWith;
		import std.array : replace;

		// an alias of a symbol, such as a function literal, has no type
		auto typeIdent = aliasDecl.type ? aliasDecl.type.isTypeIdentifier() : null;

		if (typeIdent is null)
		{
			return;
		}

		string aliasName = cast(string) aliasDecl.ident.toString();
		string targetName = cast(string) typeIdent.ident.toString();

		foreach(func; functions.nonVoidFuncs.byKey())
		{
			if (func.endsWith(targetName) || func.canFind(targetName ~ "."))
			{
				string newAliasName = func.replace(targetName, aliasName);
				functions.nonVoidFuncs[newAliasName] = true;
			}
		}
	}

	static foreach (NodeType; AliasSeq!(
		AST.WhileStatement, AST.ForStatement, AST.DoStatement, AST.ForeachRangeStatement,
		AST.ForeachStatement, AST.SwitchStatement, AST.SynchronizedStatement, AST.WithStatement,
		AST.TryCatchStatement, AST.TryFinallyStatement))
	{
		override void visit(NodeType statement)
		{
			DiscardedCalls(this).recordDiscardedCall(statement._body);
			super.visit(statement);
		}
	}

	override void visit(AST.CompoundStatement compoundStatement)
	{
		foreach (statement; compoundStatement.statements)
		{
			DiscardedCalls(this).recordDiscardedCall(statement);
			statement.accept(this);
		}
	}

	override void visit(AST.IfStatement ifStatement)
	{
		DiscardedCalls(this).recordDiscardedCall(ifStatement.ifbody);
		DiscardedCalls(this).recordDiscardedCall(ifStatement.elsebody);
		super.visit(ifStatement);
	}

	private static struct FunctionIndex
	{
		bool[string] nonVoidFuncs;
		bool[string] voidFuncs;
	}

	FunctionIndex functions;

	private extern (D) static struct DiscardedCalls
	{
		UnusedResultChecker analyzer;

		string buildFullyQualifiedName(string funcName)
		{
			import std.array : join;

			if (analyzer.aggregateStack.length == 0)
			{
				return funcName;
			}

			return analyzer.aggregateStack.join(".") ~ "." ~ funcName;
		}

		/// Remembers a call statement; it is reported once every declaration of the module is known.
		void recordDiscardedCall(AST.Statement statement)
		{
			import dscanner.analysis.source_range : extentOf;

			auto exprStatement = statement is null ? null : statement.isExpStatement();
			auto callExpr = exprStatement is null ? null : exprStatement.exp.isCallExp();

			if (callExpr is null)
			{
				return;
			}

			string funcName;

			if (auto identExpr = callExpr.e1.isIdentifierExp())
			{
				funcName = cast(string) identExpr.ident.toString();
			}
			else if (auto dotIdExpr = callExpr.e1.isDotIdExp())
			{
				funcName = buildFullyQualifiedCallName(dotIdExpr);
			}

			analyzer.discardedCalls ~= DiscardedCall(funcName, extentOf(analyzer.source, callExpr.e1));
		}

		string buildFullyQualifiedCallName(AST.DotIdExp dotIdExpr)
		{
			import std.algorithm : reverse;
			import std.array : join;

			import std.array : appender;

			auto nameStack = appender!(string[])();
			nameStack.put(cast(string) dotIdExpr.ident.toString());

			auto lastExpr = dotIdExpr.e1;

			while (lastExpr.isDotIdExp())
			{
				auto current = lastExpr.isDotIdExp();
				nameStack.put(cast(string) current.ident.toString());
				lastExpr = current.e1;
			}

			if (auto identExpr = lastExpr.isIdentifierExp())
			{
				nameStack.put(cast(string) identExpr.ident.toString());
			}

			return nameStack.data.reverse.join(".");
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;
	import std.stdio : stderr;
	import std.format : format;

	StaticAnalysisConfig sac = disabledConfig();
	sac.unused_result = Check.enabled;

	assertAnalyzerWarningsDMD(q{
		void fun() {}
        void main()
        {
            fun();
        }
    }c, sac);

	assertAnalyzerWarningsDMD(q{
        alias noreturn = typeof(*null);
        noreturn fun() { while (1) {} }
        noreturn main()
        {
            fun();
        }
    }c, sac);

	enum string MSG = "Function return value is discarded";
	assertAnalyzerWarningsDMD(q{
        int fun() { return 1; }
        void main()
        {
            fun(); /+
            ^^^ [warn]: %s +/
        }
    }c.format(MSG), sac);

	assertAnalyzerWarningsDMD(q{
        struct Foo
        {
            static bool get()
            {
                return false;
            }
        }
        alias Bar = Foo;
        void main()
        {
            Bar.get(); /+
            ^^^^^^^ [warn]: %s +/
            Foo.bar.get();
        }
    }c.format(MSG), sac);

	assertAnalyzerWarningsDMD(q{
        void main()
        {
            void fun() {}
            fun();
        }
    }c, sac);

	assertAnalyzerWarningsDMD(q{
        void main()
        {
            int fun() { return 1; }
            fun(); /+
            ^^^ [warn]: %s +/
        }
    }c.format(MSG), sac);

	assertAnalyzerWarningsDMD(q{
        int fun() { return 1; }
        void main()
        {
            cast(void) fun();
        }
    }c, sac);

	assertAnalyzerWarningsDMD(q{
        void fun() { }
        alias gun = fun;
        void main()
        {
            gun();
        }
    }c, sac);

	assertAnalyzerWarningsDMD(q{
        int fun() { return 1; }
        void main()
        {
        	if (true)
            	fun(); /+
            	^^^ [warn]: %s +/
            else
            	fun(); /+
            	^^^ [warn]: %s +/
        }
    }c.format(MSG, MSG), sac);

	assertAnalyzerWarningsDMD(q{
        int fun() { return 1; }
        void main()
        {
        	while (true)
            	fun(); // [warn]: %s
        }
    }c.format(MSG), sac);

	assertAnalyzerWarningsDMD(q{
        int fun() { return 1; }
        alias gun = fun;
        void main()
        {
            gun(); // [warn]: %s
        }
    }c.format(MSG), sac);

	assertAnalyzerWarningsDMD(q{
        void main()
        {
            void fun() {}
            fun();
        }
    }c, sac);

    // an alias of a symbol rather than a type
    assertAnalyzerWarningsDMD(q{
        void main()
        {
            alias f = (int a) => a;
        }
    }c, sac);

	stderr.writeln("Unittest for UnusedResultChecker passed");

	assertAnalyzerWarningsDMD(q{
        struct Builder
        {
            int read() { return 1; }
            void read(int value) {}
        }
        void main()
        {
            Builder builder;
            builder.read(1);
        }
    }c, sac);

	assertAnalyzerWarningsDMD(q{
        void main()
        {
            convert(1);
        }
        int convert(int value) { return value; }
        void convert(ref int output, int value) {}
    }c, sac);

	assertAnalyzerWarningsDMD(q{
        interface Mapper
        {
            int handler(int value);
        }
        void run(void delegate(int) handler)
        {
            handler(1);
        }
    }c, sac);

	assertAnalyzerWarningsDMD(q{
        void main()
        {
            later(); /+
            ^^^^^ [warn]: %s +/
        }
        int later() { return 1; }
    }c.format(MSG), sac);
}
