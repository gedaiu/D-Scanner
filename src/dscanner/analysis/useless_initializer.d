//          Copyright Basile Burg 2017.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)
module dscanner.analysis.useless_initializer;

import dscanner.analysis.base;
import dscanner.analysis.source_range : balancedEnd, extentOf;
import dmd.astenums : STC, TY;
import std.format : format;

// Struct.init is recognized only for same-module structs without pointer or array suffixes.

/// Detects explicit initializers that match the default value.
extern (C++) final class UselessInitializerChecker(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"useless_initializer";

	private enum KEY = "dscanner.useless-initializer";
	private enum MSG = "Variable '%s' initializer is useless because it does not differ from the default value";

	private struct StructInfo
	{
		string name;
		bool shouldErrorOnInit;
		bool isBeingVisited;
	}

	StructInfo[string] visitedStructs;
	string[] structStack;
	bool inTest;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.UserAttributeDeclaration userAttribute)
	{
		if (shouldIgnoreDecl(userAttribute, KEY))
		{
			return;
		}

		super.visit(userAttribute);
	}

	override void visit(AST.Module mod)
	{
		if (shouldIgnoreDecl(mod.userAttribDecl(), KEY))
		{
			return;
		}

		super.visit(mod);
	}

	override void visit(AST.UnitTestDeclaration unitTestDecl)
	{
		if (testCode == TestCode.skip)
		{
			return;
		}

		inTest = true;
		super.visit(unitTestDecl);
		inTest = false;
	}

	override void visit(AST.StructDeclaration structDecl)
	{
		if (inTest || structDecl.ident is null)
		{
			return;
		}

		string structName = cast(string) structDecl.ident.toString();

		if (isNestedStruct())
		{
			structName = structStack[$ - 1] ~ "." ~ structName;
		}

		bool isDisabled = (structDecl.storage_class & STC.disable) != 0;
		visitedStructs[structName] = StructInfo(structName, !isDisabled, isBeingVisited: true);
		structStack ~= structName;
		super.visit(structDecl);

		visitedStructs[structName].isBeingVisited = false;
		structStack.length--;
	}

	private bool isNestedStruct()
	{
		if (structStack.length >= 1)
		{
			return visitedStructs[structStack[$ - 1]].isBeingVisited;
		}

		return false;
	}

	override void visit(AST.CtorDeclaration ctorDeclaration)
	{
		super.visit(ctorDeclaration);

		bool isDefaultCtor = ctorDeclaration.getParameterList().length() == 0;

		if (structStack.length == 0 || !isDefaultCtor)
		{
			return;
		}

		auto structName = structStack[$ - 1];

		if (!visitedStructs[structName].isBeingVisited || !visitedStructs[structName].shouldErrorOnInit)
		{
			return;
		}

		bool isDisabled = (ctorDeclaration.storage_class & STC.disable) != 0;
		visitedStructs[structName].shouldErrorOnInit = !isDisabled;
	}

	override void visit(AST.VarDeclaration varDecl)
	{
		import std.format : format;

		super.visit(varDecl);

		// Manifest constants need an initializer, and documented declarations may need it in generated Ddoc (issue 474).
		if (varDecl._init is null || varDecl.storage_class & STC.manifest || varDecl.comment())
		{
			return;
		}

		string msg = MSG.format(varDecl.ident.toString());

		auto expInit = varDecl._init.isExpInitializer();

		if (expInit && DefaultInitializer.isRedundantExpInit(expInit.exp, varDecl.type, visitedStructs))
		{
			addErrorMessage(extentOf(source, expInit.exp), KEY, msg);
		}

		auto arrInit = varDecl._init.isArrayInitializer();

		if (!arrInit)
		{
			return;
		}

		if (arrInit.dim == 0 && arrInit.index.length == 0 && arrInit.value.length == 0)
		{
			const start = arrInit.loc.fileOffset;
			addErrorMessage([start, balancedEnd(source, start, start)], KEY, msg);
		}
	}

	// Delegates inside `typeof` can be compile-time type probes (issue 473).
	override void visit(AST.TypeTypeof _)
	{
	}

	// Expressions in `__traits(compiles)` probe validity (issue 473).
	override void visit(AST.TraitsExp traitsExp)
	{
		if (traitsExp.ident.toString() == "compiles")
		{
			return;
		}

		super.visit(traitsExp);
	}

	private extern (D) static struct DefaultInitializer
	{
		static bool isBasicTypeConstant(TY type)
		{
			return (type >= TY.Tint8 && type <= TY.Tdchar) || type == TY.Tint128 || type == TY.Tuns128;
		}

		static bool isRedundantExpInit(AST.Expression exp, AST.Type declaredType, StructInfo[string] visitedStructs)
		{
			if (auto intExp = exp.isIntegerExp())
			{
				return intExp.getInteger() == 0;
			}

			auto member = exp.isDotIdExp();

			if (!member)
			{
				return exp.isNullExp() !is null;
			}

			if (!member.ident || member.ident.toString() != "init")
			{
				return false;
			}

			if (declaredType && isBasicTypeConstant(declaredType.ty))
			{
				return true;
			}

			auto declaration = computeStructNameFromDotChain(member) in visitedStructs;
			return declaration && declaration.shouldErrorOnInit;
		}

		static string computeStructNameFromDotChain(AST.DotIdExp dotIdExp)
		{
			if (dotIdExp.ident is null)
			{
				return "";
			}

			string name;
			auto parent = dotIdExp.e1;

			while (parent && parent.isDotIdExp())
			{
				auto dotIdParent = parent.isDotIdExp();

				if (dotIdParent.ident is null)
				{
					return "";
				}

				name = cast(string) dotIdParent.ident.toString() ~ "." ~ name;
				parent = dotIdParent.e1;
			}

			auto idExp = parent.isIdentifierExp();

			if (!idExp || !idExp.ident)
			{
				return "";
			}

			string structName = cast(string) idExp.ident.toString();

			if (name.length > 0)
			{
				return structName ~ "." ~ name[0 .. $ - 1];
			}

			return structName;
		}
	}
}

@system unittest
{
	import dscanner.analysis.config : Check, disabledConfig, StaticAnalysisConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig;
	sac.useless_initializer = Check.enabled;
	enum msgS = "Variable 's' initializer is useless because it does not differ from the default value";

	assertAnalyzerWarningsDMD(q{
		struct Outer
		{
			struct Inner {}
		}
		Outer.Inner s = Outer.Inner.init; // [warn]: %s
	}c.format(msgS), sac);

	// fails
	enum msgA = "Variable 'a' initializer is useless because it does not differ from the default value";
	assertAnalyzerWarningsDMD(q{
		struct S {}
		ubyte a = 0x0; /+
		          ^^^ [warn]: %s +/
		int a = 0; /+
		        ^ [warn]: %s +/
		ulong a = 0; /+
		          ^ [warn]: %s +/
		int* a = null; /+
		         ^^^^ [warn]: %s +/
		Foo* a = null; /+
		         ^^^^ [warn]: %s +/
		int[] a = null; /+
		          ^^^^ [warn]: %s +/
		int[] a = []; /+
		          ^^ [warn]: %s +/
		string a = null; /+
		           ^^^^ [warn]: %s +/
		string a = null; /+
		           ^^^^ [warn]: %s +/
		wstring a = null; /+
		            ^^^^ [warn]: %s +/
		dstring a = null; /+
		            ^^^^ [warn]: %s +/
		size_t a = 0; /+
		           ^ [warn]: %s +/
		ptrdiff_t a = 0; /+
		              ^ [warn]: %s +/
		string a = []; /+
		           ^^ [warn]: %s +/
		char[] a = null; /+
		           ^^^^ [warn]: %s +/
		int a = int.init; /+
		        ^^^^^^^^ [warn]: %s +/
		char a = char.init; /+
		         ^^^^^^^^^ [warn]: %s +/
		S s = S.init; /+
		      ^^^^^^ [warn]: %s +/
		bool a = false; /+
		         ^^^^^ [warn]: %s +/
	}.format(msgA, msgA, msgA, msgA, msgA, msgA, msgA, msgA, msgA, msgA, msgA,
			msgA, msgA, msgA, msgA, msgA, msgA, msgS, msgA), sac);

	// passes
	assertAnalyzerWarningsDMD(q{
		struct D {@disable this();}
		struct E {this() @disable;}
		ubyte a = 0xFE;
		int a = 1;
		ulong a = 1;
		int* a = &a;
		Foo* a = &a;
		int[] a = &a;
		int[] a = [0];
		string a = "sdf";
		string a = "sdg"c;
		wstring a = "sdg"w;
		dstring a = "fgh"d;
		string a = q{int a;};
		size_t a = 1;
		ptrdiff_t a;
		ubyte a;
		int a;
		ulong a;
		int* a;
		Foo* a;
		int[] a;
		string a;
		wstring a;
		dstring a;
		string a = ['a'];
		string a = "";
		string a = ""c;
		wstring a = ""w;
		dstring a = ""d;
		string a = q{};
		char[] a = "ze";
		S s = S(0,1);
		S s = s.call();
		enum {a}
		enum ubyte a = 0;
		int a = 0; /// Documented with default initializer
		static assert(is(typeof((){T t = T.init;})));
		void foo(){__traits(compiles, (){int a = 0;}).writeln;}
		bool a;
		D d = D.init;
		E e = E.init;
		NotKnown nk = NotKnown.init;
	}, sac);

	// passes
	assertAnalyzerWarningsDMD(q{
		@("nolint(dscanner.useless-initializer)")
		int x = 0;
		int a = 0; /+
		        ^ [warn]: %s +/

		@("nolint(dscanner.useless-initializer)")
		int f() {
			int a = 0;
		}

		struct nolint { string s; }

		@("nolint(dscanner.useless-initializer)")
		int c = 0;
		int s = 0; // [warn]: %s

		@("nolint(other_check, dscanner.useless-initializer, another_one)")
		int e = 0;

		@("nolint(other_check, another_one, dscanner.useless-initializer)")
		int f = 0;

	}c.format(msgA, msgS), sac);

	// passes (disable check at module level)
	assertAnalyzerWarningsDMD(q{
		@("nolint(dscanner.useless-initializer)")
		module my_module;

		int a = 0;

		int f() {
			int a = 0;
		}
	}c, sac);

	stderr.writeln("Unittest for UselessInitializerChecker passed.");
}
