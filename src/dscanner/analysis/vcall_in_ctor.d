//          Copyright Basile Burg 2017.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//
module dscanner.analysis.vcall_in_ctor;

import dscanner.analysis.base;
import dmd.astenums : STC;

/// Flags constructor calls that can dispatch to a derived instance before its construction has finished.
extern (C++) final class VcallCtorChecker(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"vcall_in_ctor";

	private enum string KEY = "dscanner.vcall_ctor";
	private enum string MSG = "a virtual call inside a constructor may lead to unexpected results in the "
		~ "derived classes";

	private static struct FuncContext
	{
		bool canBeVirtual;
		bool hasNonVirtualVis;
		bool hasNonVirtualStg;
		bool inCtor;
	}

	private static struct CallContext
	{
		string funcName;
		size_t[2] range;
	}

	bool[string] virtualFuncs;
	CallContext[] ctorCalls;
	bool isFinal;

	extern (D) this(string filename, TestCode testCode = TestCode.analyse)
	{
		super(filename, testCode);
	}

	override void visit(AST.ClassDeclaration classDecl)
	{
		scopes.contexts ~= FuncContext((classDecl.storage_class & STC.final_) == 0 && !isFinal);
		super.visit(classDecl);
		checkForVirtualCalls();
		scopes.popContext();
	}

	override void visit(AST.StructDeclaration structDecl)
	{
		scopes.contexts ~= FuncContext.init;
		super.visit(structDecl);
		checkForVirtualCalls();
		scopes.popContext();
	}

	private void checkForVirtualCalls()
	{
		foreach (call; ctorCalls)
		{
			if (call.funcName in virtualFuncs)
			{
				addErrorMessage(call.range, KEY, MSG);
			}
		}
	}

	override void visit(AST.VisibilityDeclaration visDecl)
	{
		import dmd.dsymbol : Visibility;

		if (scopes.contexts.length == 0)
		{
			super.visit(visDecl);
			return;
		}

		bool oldVis = scopes.currentContext.hasNonVirtualVis;
		scopes.currentContext.hasNonVirtualVis = visDecl.visibility.kind == Visibility.Kind.private_
			|| visDecl.visibility.kind == Visibility.Kind.package_;
		super.visit(visDecl);
		scopes.currentContext.hasNonVirtualVis = oldVis;
	}

	override void visit(AST.StorageClassDeclaration stgDecl)
	{
		bool oldFinal = isFinal;
		scope (success) isFinal = oldFinal;
		isFinal = (stgDecl.stc & STC.final_) != 0;

		bool oldStg;

		if (scopes.contexts.length > 0)
		{
			oldStg = scopes.currentContext.hasNonVirtualStg;
			scopes.currentContext.hasNonVirtualStg = !(stgDecl.stc & STC.static_ || stgDecl.stc & STC.final_);
		}

		super.visit(stgDecl);

		if (scopes.contexts.length > 0)
		{
		 scopes.currentContext.hasNonVirtualStg = oldStg;
		}
	}

	override void visit(AST.FuncDeclaration funcDecl)
	{
		if (scopes.contexts.length == 0)
		{
			super.visit(funcDecl);
			return;
		}

		bool hasVirtualBody;

		if (funcDecl.fbody !is null)
		{
			auto funcBody = funcDecl.fbody.isCompoundStatement();
			hasVirtualBody = funcBody !is null && funcBody.statements.length == 0;
		}
		else
		{
			hasVirtualBody = true;
		}

		bool hasNonVirtualStg = scopes.currentContext.hasNonVirtualStg
			|| funcDecl.storage_class & STC.static_ || funcDecl.storage_class & STC.final_;

		const hasNonVirtualContext = !scopes.currentContext.canBeVirtual || scopes.currentContext.hasNonVirtualVis;

		if (hasNonVirtualContext || hasNonVirtualStg || !hasVirtualBody)
		{
			super.visit(funcDecl);
			return;
		}

		string funcName = cast(string) funcDecl.ident.toString();
		virtualFuncs[funcName] = true;
	}

	override void visit(AST.CtorDeclaration ctorDecl)
	{
		if (scopes.contexts.length == 0)
		{
			super.visit(ctorDecl);
			return;
		}

		scopes.currentContext.inCtor = true;
		super.visit(ctorDecl);
		scopes.currentContext.inCtor = false;
	}

	override void visit(AST.CallExp callExp)
	{
		super.visit(callExp);

		if (scopes.contexts.length == 0)
		{
		 return;
		}

		auto identExp = callExp.e1.isIdentifierExp();

		if (!scopes.currentContext.inCtor || identExp is null)
		{
		 return;
		}

		string funcCall = cast(string) identExp.ident.toString();
		ctorCalls ~= CallContext(funcCall, [identExp.loc.fileOffset, identExp.loc.fileOffset + funcCall.length]);
	}

	private extern (D) static struct FunctionScopes
	{
		FuncContext[] contexts;

		ref currentContext() @property
		{
			return contexts[$ - 1];
		}

		void popContext()
		{
			contexts.length--;
		}
	}

	FunctionScopes scopes;
}

unittest
{
	import std.format : format;
    import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
    import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;
    import std.format : format;
    import std.stdio : stderr;

    StaticAnalysisConfig sac = disabledConfig();
    sac.vcall_in_ctor = Check.enabled;
    string MSG = "a virtual call inside a constructor may lead to unexpected results in the derived classes";

    // fails
    assertAnalyzerWarningsDMD(q{
        class Bar
        {
            this(){foo();} /+
                   ^^^ [warn]: %s +/
            private:
            public void foo(){}
        }
    }c.format(MSG), sac);

    assertAnalyzerWarningsDMD(q{
        class Bar
        {
            this()
            {
                foo(); /+
                ^^^ [warn]: %s +/
                foo(); /+
                ^^^ [warn]: %s +/
                bar();
            }
            private: void bar();
            public{void foo(){}}
        }
    }c.format(MSG, MSG), sac);

    assertAnalyzerWarningsDMD(q{
        class Bar
        {
            this()
            {
                foo();
                bar(); /+
                ^^^ [warn]: %s +/
            }
            private: public void bar();
            private {void foo(){}}
        }
    }c.format(MSG), sac);

    // passes
    assertAnalyzerWarningsDMD(q{
        class Bar
        {
            this(){foo();}
            private void foo(){}
        }
    }, sac);

    assertAnalyzerWarningsDMD(q{
        class Bar
        {
            this(){foo();}
            private {void foo(){}}
        }
    }, sac);

    assertAnalyzerWarningsDMD(q{
        class Bar
        {
            this(){foo();}
            final void foo(){}
        }
    }, sac);

    assertAnalyzerWarningsDMD(q{
        final class Bar
        {
            public:
            this(){foo();}
            void foo(){}
        }
    }, sac);

    assertAnalyzerWarningsDMD(q{
        class Bar
        {
            public:
            this(){foo();}
            void foo(T)(){}
        }
    }, sac);

    assertAnalyzerWarningsDMD(q{
        class Foo
        {
            static void nonVirtual();
            this(){nonVirtual();}
        }
    }, sac);

    assertAnalyzerWarningsDMD(q{
        class Foo
        {
            package void nonVirtual();
            this(){nonVirtual();}
        }
    }, sac);

    assertAnalyzerWarningsDMD(q{
        class C {
            static struct S {
            public:
                this(int) {
                    foo();
                }
                void foo() {}
            }
        }
    }, sac);

    stderr.writeln("Unittest for VcallCtorChecker passed");
}
