module dscanner.analysis.vague_names;

import dscanner.analysis.base;

/// Checks for declared names that say nothing, such as data, temp or obj
extern (C++) class VagueNamesCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"vague_names_check";

	enum string KEY = "dscanner.style.vague_names";
	enum string MESSAGE = "Name `%s` is vague; use a name that says what it holds.";
	enum string TYPE_SUFFIX_MESSAGE = "Type `%s` ends in `%s`, a technical role; name it after the domain concept it represents.";

	private string[] vagueNames;
	private string[] vagueTypeSuffixes;
	private size_t annotationDepth;

	extern (D) this(string fileName, bool skipTests = false, string vagueNames = "", string vagueTypeSuffixes = "")
	{
		super(fileName, skipTests);
		this.vagueNames = commaSeparated(vagueNames);
		this.vagueTypeSuffixes = commaSeparated(vagueTypeSuffixes);
	}

	extern (D) private static string[] commaSeparated(string list)
	{
		import std.algorithm.iteration : filter, map, splitter;
		import std.array : array;
		import std.string : strip;

		return list.splitter(',').map!strip.filter!"a.length".array;
	}

	override void visit(AST.ClassDeclaration classDeclaration)
	{
		reportIfVagueType(classDeclaration);
		super.visit(classDeclaration);
	}

	override void visit(AST.InterfaceDeclaration interfaceDeclaration)
	{
		reportIfVagueType(interfaceDeclaration);
		super.visit(interfaceDeclaration);
	}

	override void visit(AST.StructDeclaration structDeclaration)
	{
		reportIfVagueType(structDeclaration);
		super.visit(structDeclaration);
	}

	extern (D) private void reportIfVagueType(AST.AggregateDeclaration aggregate)
	{
		import std.algorithm.searching : endsWith, find;
		import std.format : format;
		import std.range : empty, front;

		if (aggregate.ident is null || aggregate.isAnonymous())
		{
			return;
		}

		const name = aggregate.ident.toString().idup;
		auto suffix = vagueTypeSuffixes.find!(candidate => name.endsWith(candidate));

		if (!suffix.empty)
		{
			addErrorMessage(nameRange(aggregate), KEY, TYPE_SUFFIX_MESSAGE.format(name, suffix.front));
		}
	}

	override void visit(AST.UserAttributeDeclaration userAttribute)
	{
		annotationDepth++;
		scope (exit)
			annotationDepth--;
		super.visit(userAttribute);
	}

	/// Annotated fields are usually serialized, so their name is part of the wire format
	override void visit(AST.VarDeclaration variable)
	{
		if (annotationDepth == 0)
		{
			reportIfVague(variable.ident.toString(), variable.loc.fileOffset);
		}

		super.visit(variable);
	}

	override void visit(AST.CompoundDeclarationStatement declarators)
	{
		foreach (statement; declarators.statements[])
		{
			auto variable = statement.isExpStatement().exp.isDeclarationExp().declaration.isVarDeclaration();

			if (variable !is null)
			{
				reportIfVague(variable.ident.toString(), variable.loc.fileOffset);
			}
		}

		super.visit(declarators);
	}

	override void visit(AST.IfStatement conditional)
	{
		if (conditional.param !is null && conditional.param.ident !is null)
		{
			reportIfVague(conditional.param.ident.toString(), conditional.param.loc.fileOffset);
		}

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
		{
			reportIfVagueSignature(func);
		}

		auto aggregate = isEponymousFunction ? (*templ.members)[0].isAggregateDeclaration() : null;

		if (aggregate !is null && aggregate.ident == templ.ident)
		{
			reportIfVagueType(aggregate);
		}

		super.visit(templ);
	}

	extern (D) private void reportIfVagueSignature(AST.FuncDeclaration func)
	{
		import std.algorithm.iteration : filter;

		reportIfVague(func.ident.toString(), func.loc.fileOffset);
		auto signature = func.type ? func.type.isTypeFunction() : null;
		auto parameters = signature && signature.parameterList.parameters ? (*signature.parameterList.parameters)[] : null;

		foreach (parameter; parameters.filter!(parameter => parameter.ident !is null))
		{
			reportIfVague(parameter.ident.toString(), parameter.loc.fileOffset);
		}
	}

	extern (D) private void reportIfVague(const(char)[] name, size_t declarationOffset)
	{
		import std.algorithm.searching : canFind;
		import std.format : format;

		if (vagueNames.canFind(name))
		{
			addErrorMessage(identifierRange(declarationOffset, name), KEY, MESSAGE.format(name));
		}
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
		struct Response
		{
			@optional Json data;
			@name("info") string info;
			@describe("payload") { Json obj; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Response
		{
			@optional Json payload;
			Json data; /+
			     ^^^^ [warn]: Name `data` is vague; use a name that says what it holds. +/
		}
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

	StaticAnalysisConfig suffixSac = disabledConfig();
	suffixSac.vague_names_check = Check.enabled;
	suffixSac.vague_type_suffixes = "Manager,Helper,Util";

	assertAnalyzerWarnings(q{
		class Invoice {}
		struct Ledger {}
		interface Mailbox {}
		void helperManager() {}
		int utilManager;
	}c, suffixSac);

	assertAnalyzerWarnings(q{
		class SessionManager {} /+
		      ^^^^^^^^^^^^^^ [warn]: Type `SessionManager` ends in `Manager`, a technical role; name it after the domain concept it represents. +/
		struct StringHelper {} /+
		       ^^^^^^^^^^^^ [warn]: Type `StringHelper` ends in `Helper`, a technical role; name it after the domain concept it represents. +/
		interface DateUtil {} /+
		          ^^^^^^^^ [warn]: Type `DateUtil` ends in `Util`, a technical role; name it after the domain concept it represents. +/
		class Box(T) {}
		class CacheHelper(T) {} /+
		      ^^^^^^^^^^^ [warn]: Type `CacheHelper` ends in `Helper`, a technical role; name it after the domain concept it represents. +/
	}c, suffixSac);
}
