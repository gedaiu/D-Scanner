module dscanner.analysis.negative_names;

import dscanner.analysis.base;
import std.format : format;

private struct BooleanName
{
	static bool isNegativeName(string name)
	{
		const words = nameWords(name);

		if (words.length == 0)
		{
			return false;
		}

		return isNegation(words[0]) || (words.length > 1 && isBooleanPrefix(words[0]) && isNegation(words[1]));
	}

	static bool isBooleanPrefix(string word)
	{
		import std.algorithm.searching : canFind;

		return ["is", "has", "can", "should", "was", "were", "will", "does", "did", "are", "may", "must"].canFind(word);
	}

	static bool isNegation(string word)
	{
		return word == "not" || word == "no";
	}

	static string[] nameWords(string name)
	{
		import std.algorithm.iteration : splitter;
		import std.uni : isLower, isUpper, toLower;

		import std.array : appender;

		auto words = appender!(string[])();

		void splitSegment(string segment)
		{
			if (segment.length == 0)
			{
				return;
			}

			size_t wordStart = 0;

			foreach (index; 1 .. segment.length)
			{
				if (!(segment[index].isUpper && segment[index - 1].isLower))
				{
					continue;
				}

				words.put(segment[wordStart .. index].toLower);
				wordStart = index;
			}

			words.put(segment[wordStart .. $].toLower);
		}

		foreach (segment; name.splitter('_'))
		{
			splitSegment(segment);
		}

		return words.data;
	}
}

/// Flags negative words in declarations, matching whole words so that names such as `isNotified` are ignored.
extern (C++) final class NegativeNamesCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"negative_names_check";

	enum string KEY = "dscanner.style.negative_names";
	enum string MESSAGE = "Name `%s` is negative; use the positive form and negate at the call site.";

	string[] allowedNames;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, string allowedNames = "")
	{
		super(fileName, testCode);
		this.allowedNames = configuredNames(allowedNames);
	}

	override void visitVarDecl(AST.VarDeclaration decl)
	{
		NegativeNameDiagnostic(this).reportIfNegative(decl.ident.toString(), nameRange(decl));
		super.visitVarDecl(decl);
	}

	override void visit(AST.IfStatement conditional)
	{
		if (conditional.param !is null && conditional.param.ident !is null)
		{
			const name = conditional.param.ident.toString();
			auto parameter = conditional.param;
			NegativeNameDiagnostic(this).reportIfNegative(name, identifierRange(parameter.loc.fileOffset, name));
		}

		super.visit(conditional);
	}

	override void visit(AST.FuncDeclaration func)
	{
		NegativeNameDiagnostic(this).reportIfNegativeDeclaration(func);
		super.visit(func);
	}

	override void visit(AST.CtorDeclaration constructor)
	{
		NegativeNameDiagnostic(this).reportIfNegativeDeclaration(constructor);
		super.visit(constructor);
	}

	override void visit(AST.TemplateDeclaration templ)
	{
		if (auto func = eponymousFunction(templ))
		{
			NegativeNameDiagnostic(this).reportIfNegativeDeclaration(func);
		}

		super.visit(templ);
	}

	private extern (D) static struct NegativeNameDiagnostic
	{
		NegativeNamesCheck analyzer;

		void reportIfNegativeDeclaration(AST.FuncDeclaration func)
		{

			reportIfNegative(func.ident.toString(), analyzer.nameRange(func));
			auto parameterList = func.type.isTypeFunction().parameterList;
			auto parameters = parameterList.parameters is null ? null : (*parameterList.parameters)[];

			foreach (parameter; parameters)
			{
				if (parameter.ident is null)
				{
					continue;
				}

				const name = parameter.ident.toString();
				reportIfNegative(name, analyzer.identifierRange(parameter.loc.fileOffset, name));
			}
		}

		void reportIfNegative(const(char)[] name, size_t[2] range)
		{
			import std.algorithm.searching : canFind;

			if (BooleanName.isNegativeName(name.idup) && !analyzer.allowedNames.canFind(name))
			{
				analyzer.addErrorMessage(range, KEY, format!MESSAGE(name));
			}
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import dmd.astcodegen : ASTCodegen;

	StaticAnalysisConfig sac = disabledConfig();
	sac.negative_names_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			bool isNotReady; /+
			     ^^^^^^^^^^ [warn]: Name `isNotReady` is negative; use the positive form and negate at the call site. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			bool notFound; /+
			     ^^^^^^^^ [warn]: Name `notFound` is negative; use the positive form and negate at the call site. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Cart
		{
			int hasNoItems; /+
			    ^^^^^^^^^^ [warn]: Name `hasNoItems` is negative; use the positive form and negate at the call site. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int itemNo;
			int itemNotValue;
			int fetchNotes;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			bool is_not_ready; /+
			     ^^^^^^^^^^^^ [warn]: %s +/
			bool no_cache; /+
			     ^^^^^^^^ [warn]: Name `no_cache` is negative; use the positive form and negate at the call site. +/
			bool has_items;
		}
	}c.format(
		NegativeNamesCheck!ASTCodegen.MESSAGE.format("is_not_ready"),
	), sac);

	assertAnalyzerWarnings(q{
		void retry(bool shouldNotRetry, int attempts) /+
		                ^^^^^^^^^^^^^^ [warn]: %s +/
		{
		}
	}c.format(
		NegativeNamesCheck!ASTCodegen.MESSAGE.format("shouldNotRetry"),
	), sac);

	assertAnalyzerWarnings(q{
		bool isNotEmpty() /+
		     ^^^^^^^^^^ [warn]: Name `isNotEmpty` is negative; use the positive form and negate at the call site. +/
		{
			return true;
		}

		struct Queue
		{
			bool noItems() /+
			     ^^^^^^^ [warn]: Name `noItems` is negative; use the positive form and negate at the call site. +/
			{
				return true;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto check = (bool isNotReady) => !isNotReady;
			auto verify = delegate(bool noCache) { return noCache; };
			auto build = () { bool notFound; /+
			                       ^^^^^^^^ [warn]: %s +/
			};
		}
	}c.format(
		NegativeNamesCheck!ASTCodegen.MESSAGE.format("notFound"),
	), sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			bool isReady;
			bool hasItems;
			bool canStart;
			int count;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int notes;
			int nothing;
			int noise;
			int node;
			int notify;
			int nominal;
			int number;
			int knot;
			int cannot;
			int cannotStart;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			bool isNotified;
			bool isNoteworthy;
			bool hasNotes;
			bool hasNodes;
			bool isNominal;
			bool shouldNotifyUser;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			bool ISNOTREADY;
			bool isnotready;
			bool nOt;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		enum Status { notFound, noItems, isNotReady }
		struct NotFound {}
		class NoItems {}
		interface IsNotReady {}
		alias NotFoundAlias = int;
		template Holder(NotFound, noType) {}
		void use(bool ready)
		{
			auto result = isNotReady || notFound || hasNoItems;
			notFound = noItems;
		}
		void guarded() nothrow {}
		}c, sac);

	assertAnalyzerWarnings(q{
		void test(int, string)
		{
		}
		void parameterless()
		{
		}
		struct Resource
		{
			this(int identifier) {}
			~this() {}
			int _;
			int __;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			bool isReady, isNotReady, hasItems; /+
			              ^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		NegativeNamesCheck!ASTCodegen.MESSAGE.format("isNotReady"),
	), sac);

	assertAnalyzerWarnings(q{
		bool notFound; /+
		     ^^^^^^^^ [warn]: Name `notFound` is negative; use the positive form and negate at the call site. +/
		bool canNotStart; /+
		     ^^^^^^^^^^^ [warn]: Name `canNotStart` is negative; use the positive form and negate at the call site. +/
		bool wasNoMatch; /+
		     ^^^^^^^^^^ [warn]: Name `wasNoMatch` is negative; use the positive form and negate at the call site. +/
		bool WereNotSent; /+
		     ^^^^^^^^^^^ [warn]: Name `WereNotSent` is negative; use the positive form and negate at the call site. +/
		bool will_not_run; /+
		     ^^^^^^^^^^^^ [warn]: Name `will_not_run` is negative; use the positive form and negate at the call site. +/
		bool doesNotExist; /+
		     ^^^^^^^^^^^^ [warn]: Name `doesNotExist` is negative; use the positive form and negate at the call site. +/
		bool didNotFinish; /+
		     ^^^^^^^^^^^^ [warn]: Name `didNotFinish` is negative; use the positive form and negate at the call site. +/
		bool areNotEqual; /+
		     ^^^^^^^^^^^ [warn]: Name `areNotEqual` is negative; use the positive form and negate at the call site. +/
		bool mayNotChange; /+
		     ^^^^^^^^^^^^ [warn]: Name `mayNotChange` is negative; use the positive form and negate at the call site. +/
		bool mustNotBeNull; /+
		     ^^^^^^^^^^^^^ [warn]: %s +/
	}c.format(
		NegativeNamesCheck!ASTCodegen.MESSAGE.format("mustNotBeNull"),
	), sac);

	assertAnalyzerWarnings(q{
		T identity(T)(T isNotValue) /+
		                ^^^^^^^^^^ [warn]: %s +/
		{
			return isNotValue;
		}
	}c.format(
		NegativeNamesCheck!ASTCodegen.MESSAGE.format("isNotValue"),
	), sac);

	assertAnalyzerWarnings(q{
		bool isNotOdd(T)(T value) /+
		     ^^^^^^^^ [warn]: Name `isNotOdd` is negative; use the positive form and negate at the call site. +/
		{
			return value % 2 == 0;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Cache
		{
			this(bool noCache) /+
			          ^^^^^^^ [warn]: Name `noCache` is negative; use the positive form and negate at the call site. +/
			{
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import config : noCache;
		void configure(int first = noCache,
		               int noCache = 1) /+
		                   ^^^^^^^ [warn]: %s +/
		{
		}
	}c.format(
		NegativeNamesCheck!ASTCodegen.MESSAGE.format("noCache"),
	), sac);

	assertAnalyzerWarnings(q{
		void test(Object o)
		{
			if (auto noError = o) /+
			         ^^^^^^^ [warn]: Name `noError` is negative; use the positive form and negate at the call site. +/
				assert(noError);
		}
	}c, sac);
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.negative_names_check = Check.enabled;
	sac.negative_names_allowed = "not, notEqual";

	assertAnalyzerWarnings(q{
		void notIn() {} /+
		     ^^^^^ [warn]: Name `notIn` is negative; use the positive form and negate at the call site. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		void not() {}
		void notEqual() {}
	}c, sac);
}
