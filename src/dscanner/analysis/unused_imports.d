module dscanner.analysis.unused_imports;

import dscanner.analysis.base;
import dscanner.analysis.source_range : SourceToken;
import dmd.tokens : TOK;

/**
 * Checks for selective (`import a : b;`) and renamed (`import r = a;`)
 * imports whose bound names never appear in the module. Plain imports can
 * not be checked without semantic analysis and are ignored.
 */
extern (C++) class UnusedImportsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"unused_imports_check";

	enum string KEY = "dscanner.suspicious.unused_import";
	enum string MESSAGE = "Imported symbol `%s` is never used.";

	private static struct ImportedName
	{
		string name;
		size_t[2] range;
	}

	private ImportedName[] importedNames;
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

		const wasVisible = isVisibleOutsideModule;
		isVisibleOutsideModule = declaration.visibility.kind >= Visibility.Kind.package_;
		super.visit(declaration);
		isVisibleOutsideModule = wasVisible;
	}

	override void visit(AST.FuncDeclaration declaration)
	{
		const wasVisible = isVisibleOutsideModule;
		isVisibleOutsideModule = false;
		super.visit(declaration);
		isVisibleOutsideModule = wasVisible;
	}

	override void visit(AST.Import imported)
	{
		import std.string : lastIndexOf;
		import dscanner.analysis.source_range : findIdentifier;

		if (isVisibleOutsideModule)
			return;

		void record(SourceToken token)
		{
			importedNames ~= ImportedName(source[token.start .. token.end].idup, [token.start, token.end]);
		}

		const moduleNameStart = imported.loc.fileOffset;
		if (imported.aliasId)
		{
			const importKeyword = cast(size_t) source[0 .. moduleNameStart].lastIndexOf("import");
			record(findIdentifier(source, importKeyword, imported.aliasId.toString()));
		}

		size_t searchFrom = moduleNameStart;
		foreach (i, name; imported.names)
		{
			const renamed = imported.aliases[i];
			const binding = findIdentifier(source, searchFrom, (renamed ? renamed : name).toString());
			record(binding);
			searchFrom = renamed ? findIdentifier(source, binding.end, name.toString()).end : binding.end;
		}
	}

	override void visit(AST.Module m)
	{
		import std.format : format;

		super.visit(m);

		bool[string] usedNames;
		if (!collectUsedNames(source, usedNames))
			return;

		foreach (imported; importedNames)
			if (imported.name !in usedNames)
				addErrorMessage(imported.range, KEY, MESSAGE.format(imported.name));
	}
}

/// Returns false when names may be hidden in strings the token scan can't see.
private bool collectUsedNames(const(char)[] source, ref bool[string] usedNames)
{
	import dscanner.analysis.source_range : tokensFrom;

	bool isInsideImport;
	auto previous = SourceToken(TOK.semicolon);
	foreach (token; tokensFrom(source, 0))
	{
		if (hidesNames(source, previous, token))
			return false;

		if (previous.value == TOK.import_ && token.value != TOK.leftParenthesis)
			isInsideImport = true;
		else if (token.value == TOK.semicolon)
			isInsideImport = false;
		else if (token.value == TOK.identifier && !isInsideImport)
			usedNames[source[token.start .. token.end].idup] = true;

		previous = token;
	}
	return true;
}

private bool hidesNames(const(char)[] source, SourceToken previous, SourceToken token)
{
	const isStringMixin = previous.value == TOK.mixin_ && token.value == TOK.leftParenthesis;
	const isMemberLookup = previous.value == TOK.leftParenthesis && source[token.start .. token.end] == "getMember";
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
