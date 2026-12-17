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
	enum string FIX_NAME = "Remove unused import";

	private ImportedName[] importNames;
	private SelectiveList[] selectiveLists;
	private SourceToken[] importTokens;
	private ImportStatementSpan[] importStatements;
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
		import std.algorithm.searching : countUntil, find;

		if (isVisibleOutsideModule)
			return;

		const moduleName = importTokens.countUntil!(token => token.start == imported.loc.fileOffset);
		if (moduleName < 0)
			return;

		const statement = importStatements.find!(span => span.contains(moduleName))[0];
		const colon = importTokens[moduleName .. statement.last].countUntil!(token => token.value == TOK.colon);
		const firstBinding = moduleName + colon + 1;
		const ownStart = imported.aliasId ? moduleName - 2 : moduleName;
		const ownEnd = imported.aliases.length
			? bindingEnd(firstBinding, imported.aliases)
			: moduleName + importTokens[moduleName .. statement.last].countUntil!(token => token.value == TOK.comma)
				.ifNegative(statement.last - moduleName);
		const isWholeStatement = statement.first == ownStart && statement.last == ownEnd;
		auto statementRemoval = isWholeStatement ? removalOf(statement) : null;

		if (imported.aliasId)
			importNames ~= ImportedName(importTokens[moduleName - 2], imported.aliases.length
				? [AutoFix.replacement([importTokens[moduleName - 2].start, importTokens[moduleName].start], "", FIX_NAME)]
				: statementRemoval);

		const isList = imported.aliases.length > 1;
		if (isList)
			selectiveLists ~= SelectiveList(null, imported.aliasId ? null : statementRemoval);

		size_t binding = firstBinding;
		foreach (index, renamed; imported.aliases)
		{
			const end = binding + (renamed ? 3 : 1);
			if (isList)
			{
				selectiveLists[$ - 1].bindings ~= [importTokens[binding].start, importTokens[end - 1].end];
				importNames ~= ImportedName(importTokens[binding], null, selectiveLists.length - 1, index);
			}
			else
				importNames ~= ImportedName(importTokens[binding], imported.aliasId
					? [AutoFix.replacement([importTokens[firstBinding - 2].end, importTokens[end - 1].end], "", FIX_NAME)]
					: statementRemoval);
			binding = end + 1;
		}
	}

	/// One removal per run of adjacent unused names in each selective list, so no two fixes overlap.
	extern (D) private void attachListFixes(const bool[string] usedNames)
	{
		import std.algorithm : filter, find, map;
		import std.array : array;

		foreach (listIndex, list; selectiveLists)
		{
			auto names = importNames.filter!(imported => imported.list == listIndex);
			bool[] isUnused = names.map!(imported => source[imported.name.start .. imported.name.end] !in usedNames).array;
			foreach (run; unusedRuns(isUnused))
			{
				AutoFix[] fixes = run[0] == 0 && run[1] == isUnused.length
					? list.wholeRemoval
					: [AutoFix.replacement(run[1] == isUnused.length
						? [list.bindings[run[0] - 1][1], list.bindings[run[1] - 1][1]]
						: [list.bindings[run[0]][0], list.bindings[run[1]][0]], "", FIX_NAME)];
				importNames.find!(imported => imported.list == listIndex && imported.position == run[0])
					[0].fixes = fixes;
			}
		}
	}

	extern (D) private size_t bindingEnd(size_t firstBinding, ref typeof(AST.Import.aliases) aliases)
	{
		import std.algorithm.iteration : map, sum;

		return firstBinding + aliases[].map!(renamed => renamed ? 4 : 2).sum - 1;
	}

	/// Deletes the statement, with its line when nothing else is on it. The line break before the
	/// statement goes, not the one after, so the whitespace cleanup never reaches into the next line.
	extern (D) private AutoFix[] removalOf(ImportStatementSpan statement)
	{
		size_t start = statement.keywordStart;
		while (start > 0 && (source[start - 1] == ' ' || source[start - 1] == '\t'))
			start--;
		if (start > 0 && source[start - 1] != '\n')
			return null;

		size_t end = statement.semicolonEnd;
		while (end < source.length && (source[end] == ' ' || source[end] == '\t'))
			end++;
		const isAloneOnLine = end >= source.length || source[end] == '\n' || source[end] == '\r';
		const lineBreak = start >= 2 && source[start - 2] == '\r' ? 2 : 1;
		if (isAloneOnLine && start >= lineBreak)
			return [AutoFix.replacement([start - lineBreak, end], "", FIX_NAME)];
		if (end < source.length && source[end] == '\n')
			return [AutoFix.replacement([start, end + 1], "", FIX_NAME)];
		return [AutoFix.replacement([statement.keywordStart, end], "", FIX_NAME)];
	}

	override void visit(AST.Module m)
	{
		import std.format : format;

		auto scan = scanTokens(source);
		if (scan.hidesNames)
			return;

		importTokens = scan.importTokens;
		importStatements = scan.importStatements;
		super.visit(m);
		attachListFixes(scan.usedNames);

		foreach (imported; importNames)
		{
			const text = source[imported.name.start .. imported.name.end];
			if (text !in scan.usedNames)
				addErrorMessage([imported.name.start, imported.name.end], KEY, MESSAGE.format(text), imported.fixes);
		}
	}
}

private struct ImportedName
{
	SourceToken name;
	AutoFix[] fixes;
	ptrdiff_t list = -1;
	size_t position;
}

/// The `[start, end)` of each name in a selective import list, and the fix removing the whole import.
private struct SelectiveList
{
	size_t[2][] bindings;
	AutoFix[] wholeRemoval;
}

/// The `[first, last)` positions of each run of consecutive `true` values.
private size_t[2][] unusedRuns(const bool[] isUnused)
{
	size_t[2][] runs;
	foreach (position, unused; isUnused)
	{
		if (!unused)
			continue;
		if (runs.length && runs[$ - 1][1] == position)
			runs[$ - 1][1] = position + 1;
		else
			runs ~= [position, position + 1];
	}
	return runs;
}

/// An import statement, with its tokens at `importTokens[first .. last]`.
private struct ImportStatementSpan
{
	size_t keywordStart, semicolonEnd;
	size_t first, last;

	bool contains(size_t tokenIndex) const
	{
		return first <= tokenIndex && tokenIndex < last;
	}
}

private size_t ifNegative(ptrdiff_t value, size_t fallback)
{
	return value < 0 ? fallback : value;
}

private struct TokenScan
{
	bool hidesNames;
	bool[string] usedNames;
	SourceToken[] importTokens;
	ImportStatementSpan[] importStatements;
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
		{
			isInsideImport = true;
			scan.importStatements ~= ImportStatementSpan(previous.start, 0, scan.importTokens.length);
		}
		else if (token.value == TOK.semicolon && isInsideImport)
		{
			isInsideImport = false;
			scan.importStatements[$ - 1].semicolonEnd = token.end;
			scan.importStatements[$ - 1].last = scan.importTokens.length;
		}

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

unittest
{
	import dscanner.analysis.helpers : assertAutoFix;

	assertAutoFix(q{
		import std.algorithm : map, filter; // fix
		import std.range : iota, chain; // fix
		import io = std.stdio : put = writeln; // fix
		import f = std.file : slurp = read; // fix
		auto g(int[] a) { put(); f.remove(); return a.filter!(x => x > 0).chain(a); }
	}c, q{
		import std.algorithm : filter; // fix
		import std.range : chain; // fix
		import std.stdio : put = writeln; // fix
		import f = std.file; // fix
		auto g(int[] a) { put(); f.remove(); return a.filter!(x => x > 0).chain(a); }
	}c, unusedImportsConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAutoFix;

	assertAutoFix(q{
		void f()
		{
			import std.stdio : writeln; // fix
			import io = std.stdio; // fix
			int x;
		}
	}c, q{
		void f()
		{
			// fix
			// fix
			int x;
		}
	}c, unusedImportsConfig());
}


version (unittest)
{
	/// Applies every warning's only fix at once, like `dscanner fix --applySingle`
	private string withSingleFixesApplied(string code)
	{
		import dscanner.analysis.autofix : applyReplacements;
		import dscanner.analysis.config : Check, disabledConfig;
		import dscanner.analysis.rundmd : analyzeDmd, parseDmdModule;
		import std.algorithm : filter, map;
		import std.array : join;
		import std.file : remove, write;

		auto config = disabledConfig();
		config.unused_imports_check = Check.enabled;
		enum fileName = "unused_imports_test.d";
		write(fileName, code);
		scope (exit)
			remove(fileName);

		auto parsed = parseDmdModule(fileName, code);
		auto changes = analyzeDmd(fileName, parsed, "test", config)[]
			.filter!(message => message.autofixes.length == 1)
			.map!(message => message.autofixes[0].expectReplacements)
			.join;
		return cast(string) applyReplacements(cast(const(ubyte)[]) code, changes);
	}
}

unittest
{
	assert(withSingleFixesApplied(q{
		import std.string : toLower, capitalize;
		import std.algorithm : map, filter, canFind;
		import std.conv : to;
		string f(string s) { return s.toLower; }
	}c) == q{
		import std.string : toLower;
		string f(string s) { return s.toLower; }
	}c);

	assert(withSingleFixesApplied(q{
		import std.algorithm : map, filter, canFind;
		auto f(int[] a) { return a.map!(x => x); }
	}c) == q{
		import std.algorithm : map;
		auto f(int[] a) { return a.map!(x => x); }
	}c);

	assert(withSingleFixesApplied(q{
		import std.algorithm : map, filter, canFind;
		auto f(int[] a) { return a.canFind(1); }
	}c) == q{
		import std.algorithm : canFind;
		auto f(int[] a) { return a.canFind(1); }
	}c);

	assert(withSingleFixesApplied(q{
		import std.algorithm : map, filter, sort, canFind;
		auto f(int[] a) { return a.map!(x => x).canFind(1); }
	}c) == q{
		import std.algorithm : map, canFind;
		auto f(int[] a) { return a.map!(x => x).canFind(1); }
	}c);
}
