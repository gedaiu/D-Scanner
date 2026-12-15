module dscanner.analysis.vague_names;

import dscanner.analysis.base;

/// Checks for declared names that say nothing, such as data, temp or obj
extern (C++) class VagueNamesCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"vague_names_check";

	enum string KEY = "dscanner.style.vague_names";
	enum string MESSAGE = "Name `%s` is vague; use a name that says what it holds.";

	private string[] vagueNames;

	extern (D) this(string fileName, bool skipTests = false, string vagueNames = "")
	{
		import std.algorithm.iteration : filter, map, splitter;
		import std.array : array;
		import std.string : strip;

		super(fileName, skipTests);
		this.vagueNames = vagueNames.splitter(',').map!strip.filter!"a.length".array;
	}

	override void visit(AST.VarDeclaration variable)
	{
		reportIfVague(variable.ident.toString(), variable.loc.fileOffset);
		super.visit(variable);
	}

	override void visit(AST.CompoundDeclarationStatement declarators)
	{
		foreach (statement; declarators.statements[])
		{
			auto variable = statement.isExpStatement().exp.isDeclarationExp().declaration.isVarDeclaration();
			if (variable !is null)
				reportIfVague(variable.ident.toString(), variable.loc.fileOffset);
		}
		super.visit(declarators);
	}

	override void visit(AST.IfStatement conditional)
	{
		if (conditional.param !is null && conditional.param.ident !is null)
			reportIfVague(conditional.param.ident.toString(), conditional.param.loc.fileOffset);
		super.visit(conditional);
	}

	override void visit(AST.FuncDeclaration func)
	{
		reportIfVagueSignature(func);
		super.visit(func);
	}

	override void visit(AST.CtorDeclaration constructor)
	{
		reportIfVagueSignature(constructor);
		super.visit(constructor);
	}

	override void visit(AST.TemplateDeclaration templ)
	{
		const isEponymousFunction = templ.members !is null && templ.members.length == 1;
		auto func = isEponymousFunction ? (*templ.members)[0].isFuncDeclaration() : null;
		if (func !is null && func.ident == templ.ident)
			reportIfVagueSignature(func);
		super.visit(templ);
	}

	extern (D) private void reportIfVagueSignature(AST.FuncDeclaration func)
	{
		import std.algorithm.iteration : filter;

		reportIfVague(func.ident.toString(), func.loc.fileOffset);
		auto signature = func.type ? func.type.isTypeFunction() : null;
		auto parameters = signature && signature.parameterList.parameters ? (*signature.parameterList.parameters)[] : null;
		foreach (parameter; parameters.filter!(parameter => parameter.ident !is null))
			reportIfVague(parameter.ident.toString(), parameter.loc.fileOffset);
	}

	extern (D) private void reportIfVague(const(char)[] name, size_t declarationOffset)
	{
		import std.algorithm.searching : canFind;
		import std.format : format;

		if (vagueNames.canFind(name))
			addErrorMessage(identifierRange(declarationOffset, name), KEY, MESSAGE.format(name));
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.vague_names_check = Check.enabled;
	sac.vague_names = "data,temp,tmp,obj,x,foo,bar,stuff,thing,info";

	assertAnalyzerWarnings(q{
		void test()
		{
			int data; /+
			    ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int data) /+
		              ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
		{
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void foo() /+
		     ^^^ [warn]: Name `foo` is vague; use a name that says what it holds. +/
		{
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto doubled = items.map!(x => x * 2);
			auto sum = (x, y) => x + y;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			foreach (x; items) {}
			foreach (data; items) {}
			foreach (i, temp; items) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		enum Kind
		{
			data,
			temp,
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		template t(x) {}
		template u(T, data) {}
		struct Box(x) {}
		void generic(T)(T item) {}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Data {}
		class Temp {}
		interface Info {}
		alias Obj = int;
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			writeln(data);
			temp = x + 1;
			foo();
			obj.bar.thing();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int userData;
		int tempo;
		int xCoord;
		int objects;
		int Data;
		int TEMP;
		int Foo;
		void setInfoText(int fooBar, int _x) {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void callback(int, string);
		alias Handler = void function(int, string);
	}c, sac);

	assertAnalyzerWarnings(q{
		int temp; /+
		    ^^^^ [warn]: Name `temp` is vague; use a name that says what it holds. +/

		struct Holder
		{
			string obj; /+
			       ^^^ [warn]: Name `obj` is vague; use a name that says what it holds. +/

			void bar() /+
			     ^^^ [warn]: Name `bar` is vague; use a name that says what it holds. +/
			{
			}
		}

		class Widget
		{
			int thing; /+
			    ^^^^^ [warn]: Name `thing` is vague; use a name that says what it holds. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int x; /+
			    ^ [warn]: Name `x` is vague; use a name that says what it holds. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int x, /+
			    ^ [warn]: Name `x` is vague; use a name that says what it holds. +/
			    count,
			    temp; /+
			    ^^^^ [warn]: Name `temp` is vague; use a name that says what it holds. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(T)(T data) /+
		               ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
		{
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void foo(T)(T count) /+
		     ^^^ [warn]: Name `foo` is vague; use a name that says what it holds. +/
		{
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Holder
		{
			this(int data) /+
			         ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
			{
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			alias data = int, temp = long;
		}
	}c, sac);

	StaticAnalysisConfig customSac = sac;
	customSac.vague_names = "blob,data";

	assertAnalyzerWarnings(q{
		void test()
		{
			int x;
			int temp;
			int blob; /+
			    ^^^^ [warn]: Name `blob` is vague; use a name that says what it holds. +/
			int data; /+
			    ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
		}
	}c, customSac);

	StaticAnalysisConfig emptySac = sac;
	emptySac.vague_names = "";

	assertAnalyzerWarnings(q{
		void foo(int data)
		{
			int x, temp;
		}
	}c, emptySac);

	StaticAnalysisConfig spacedSac = sac;
	spacedSac.vague_names = "blob, data";

	assertAnalyzerWarnings(q{
		void test()
		{
			int data; /+
			    ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
		}
	}c, spacedSac);

	StaticAnalysisConfig emptyEntriesSac = sac;
	emptyEntriesSac.vague_names = "blob,, ,";

	assertAnalyzerWarnings(q{
		void test()
		{
			int data;
			int count;
		}
	}c, emptyEntriesSac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (auto data = new Object) /+
			         ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
				assert(data);
		}
	}c, sac);
}
