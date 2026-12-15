module dscanner.analysis.unused_imports;

import dscanner.analysis.base;
import dscanner.analysis.source_range : SourceToken;
import dmd.tokens : TOK;

/**
 * Checks for selective (`import a : b;`) and renamed (`import r = a;`)
 * imports whose bound names never appear in the module. Plain imports can
 * not be checked without semantic analysis and are ignored.
 *
 * Known limitations: names are tracked module-wide rather than per scope,
 * and a template mixin defined in another module that uses an import from
 * its instantiation site is not seen, so that import is reported as unused.
 * Modules using string mixins, interpolated strings or `__traits` member
 * lookups are skipped, and any `foreach` counts as a use of the range
 * primitives.
 */
extern (C++) class UnusedImportsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"unused_imports_check";

	enum string KEY = "dscanner.suspicious.unused_import";
	enum string MESSAGE = "Imported symbol `%s` is never used.";

	private SourceToken[] importNames;
	private SourceToken[] importTokens;
	private bool isVisibleOutsideModule;

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.StaticForeachDeclaration declaration)
	{
		super.visit(declaration);
		acceptStaticForeachOperands(declaration.sfe, this);
	}

	override void visit(AST.VisibilityDeclaration declaration)
	{
		import dmd.dsymbol : Visibility;

		visitWithVisibility(declaration, declaration.visibility.kind >= Visibility.Kind.package_);
	}

	override void visit(AST.ImportStatement statement)
	{
		visitWithVisibility(statement, false);
	}

	override void visit(AST.TemplateDeclaration declaration)
	{
		visitWithVisibility(declaration, declaration.ismixin);
	}

	extern (D) private void visitWithVisibility(Node)(Node node, bool isVisible)
	{
		const wasVisible = isVisibleOutsideModule;
		isVisibleOutsideModule = isVisible;
		super.visit(node);
		isVisibleOutsideModule = wasVisible;
	}

	override void visit(AST.Import imported)
	{
		import std.algorithm.searching : countUntil;

		if (isVisibleOutsideModule)
			return;

		const moduleName = importTokens.countUntil!(token => token.start == imported.loc.fileOffset);
		if (moduleName < 0)
			return;

		if (imported.aliasId)
			importNames ~= importTokens[moduleName - 2];

		auto binding = importTokens[moduleName .. $].countUntil!(token => token.value == TOK.colon) + moduleName + 1;
		foreach (renamed; imported.aliases)
		{
			importNames ~= importTokens[binding];
			binding += renamed ? 4 : 2;
		}
	}

	override void visit(AST.Module m)
	{
		import std.format : format;

		auto scan = scanTokens(source);
		if (scan.hidesNames)
			return;

		importTokens = scan.importTokens;
		super.visit(m);

		foreach (name; importNames)
		{
			const text = source[name.start .. name.end];
			if (text !in scan.usedNames)
				addErrorMessage([name.start, name.end], KEY, MESSAGE.format(text));
		}
	}
}

private struct TokenScan
{
	bool hidesNames;
	bool[string] usedNames;
	SourceToken[] importTokens;
}

private TokenScan scanTokens(const(char)[] source)
{
	import dscanner.analysis.source_range : tokensFrom;

	TokenScan scan;
	bool isInsideImport;
	auto previous = SourceToken(TOK.semicolon);
	auto beforePrevious = previous;
	foreach (token; tokensFrom(source, 0))
	{
		if (hidesNames(source, beforePrevious, previous, token))
			return TokenScan(true);

		if (previous.value == TOK.import_ && token.value != TOK.leftParenthesis)
			isInsideImport = true;
		else if (token.value == TOK.semicolon)
			isInsideImport = false;

		if (isInsideImport)
			scan.importTokens ~= token;
		else if (token.value == TOK.identifier)
			scan.usedNames[source[token.start .. token.end].idup] = true;
		else if (token.value == TOK.foreach_ || token.value == TOK.foreach_reverse_)
			foreach (primitive; rangePrimitives)
				scan.usedNames[primitive] = true;

		beforePrevious = previous;
		previous = token;
	}
	return scan;
}

/// `foreach` calls these implicitly, so an import of them is a use.
private immutable rangePrimitives = ["empty", "front", "popFront", "back", "popBack"];

/// Traits that name a symbol through a string.
private immutable memberLookupTraits = ["getMember", "hasMember", "getOverloads", "getVirtualMethods", "getVirtualFunctions"];

private bool hidesNames(const(char)[] source, SourceToken beforePrevious, SourceToken previous, SourceToken token)
{
	import std.algorithm.searching : canFind;

	const isStringMixin = previous.value == TOK.mixin_ && token.value == TOK.leftParenthesis;
	const isTraits = beforePrevious.value == TOK.traits && previous.value == TOK.leftParenthesis;
	const isMemberLookup = isTraits && memberLookupTraits.canFind(source[token.start .. token.end]);
	return isStringMixin || isMemberLookup || token.value == TOK.interpolated;
}

version (unittest)
{
	private auto unusedImportsConfig()
	{
		import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;

		StaticAnalysisConfig config = disabledConfig();
		config.unused_imports_check = Check.enabled;
		return config;
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.algorithm : map;
		import std.range : isInputRange;
		import std.traits : Unqual;
		import std.typecons : Nullable;
		import std.meta : AliasSeq;

		@(Nullable!int.init)
		void f(T)(T value) if (isInputRange!T)
		{
			static if (is(Unqual!T == int)) {}
			alias Seq = AliasSeq!();
			value.map!(a => a);
		}
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.stdio;
		public import std.range : iota;
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.conv : to;
		mixin("int x = 1.to!int;");
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import io = std.stdio;
		void f() { io.writeln(); }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.algorithm : map, filter; /+
		                       ^^^ [warn]: Imported symbol `map` is never used. +/
		auto f(int[] a) { return a.filter!(x => x > 0); }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import io = std.stdio; /+
		       ^^ [warn]: Imported symbol `io` is never used. +/
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import f = std.file : slurp = read; /+
		       ^ [warn]: Imported symbol `f` is never used. +/
		void g() { slurp(); }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import f = std.file : slurp = read; /+
		                      ^^^^^ [warn]: Imported symbol `slurp` is never used. +/
		void g() { f.write(); read(); }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		void f()
		{
			import std.stdio : writeln; /+
			                   ^^^^^^^ [warn]: Imported symbol `writeln` is never used. +/
		}
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.traits : isIntegral;
		static if (isIntegral!int) import std.conv;
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		package import std.stdio : writeln;
		package(std) import io = std.stdio;
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.math.constants : PI;
		auto f() { return i"$(PI)"; }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module demo;
		import std.stdio : writeln;
		void f() { __traits(getMember, demo, "writeln")("hi"); }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.conv : to;
		enum text = import("a.txt").to!string;
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		public void f()
		{
			import std.stdio : writeln; /+
			                   ^^^^^^^ [warn]: Imported symbol `writeln` is never used. +/
		}
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.stdio : writeln; /+
		                   ^^^^^^^ [warn]: Imported symbol `writeln` is never used. +/
		public import std.stdio : other = writeln;
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.stdio : put = writeln, writeln = write; /+
		                                  ^^^^^^^ [warn]: Imported symbol `writeln` is never used. +/
		void f() { put(); }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import io = /* ; */ std.stdio; /+
		       ^^ [warn]: Imported symbol `io` is never used. +/
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.range.primitives : empty;
		struct R { int front; void popFront() {} }
		void f() { foreach (x; R()) {} }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module demo;
		import std.stdio : writeln;
		static assert(__traits(hasMember, demo, "writeln"));
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		mixin template M() { import std.stdio : writeln; }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.stdio : writeln; /+
		                   ^^^^^^^ [warn]: Imported symbol `writeln` is never used. +/
		void f(bool getMember) { assert(getMember); }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import io = /* import */ std.stdio; /+
		       ^^ [warn]: Imported symbol `io` is never used. +/
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.stdio : stdio = writeln; /+
		                   ^^^^^ [warn]: Imported symbol `stdio` is never used. +/
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		public void f(T)()
		{
			import std.stdio : writeln; /+
			                   ^^^^^^^ [warn]: Imported symbol `writeln` is never used. +/
		}
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module demo;
		import std.math : sqrt;
		static assert(__traits(getOverloads, demo, "sqrt").length > 0);
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		struct S
		{
			public this(int n)
			{
				import io = std.stdio; /+
				       ^^ [warn]: Imported symbol `io` is never used. +/
			}
		}
	}c, unusedImportsConfig());
}
