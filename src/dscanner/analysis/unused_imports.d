module dscanner.analysis.unused_imports;

import dscanner.analysis.base;
import dscanner.analysis.source_range : SourceToken;
import dmd.tokens : TOK;

/// Flags selective and renamed imports whose names are absent module-wide. External template mixins can hide uses.
extern (C++) final class UnusedImportsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	private alias VisibilityKind = AST.Visibility.Kind;
	mixin AnalyzerInfo!"unused_imports_check";

	enum string KEY = "dscanner.suspicious.unused_import";
	enum string MESSAGE = "Imported symbol `%s` is never used.";
	enum string FIX_NAME = "Remove unused import";

	ImportedName[] importNames;
	SelectiveList[] selectiveLists;
	SourceToken[] importTokens;
	ImportStatementSpan[] importStatements;
	bool isVisibleOutsideModule;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.StaticForeachDeclaration declaration)
	{
		super.visit(declaration);
		acceptStaticForeachOperands(declaration.sfe, this);
	}

	override void visit(AST.VisibilityDeclaration declaration)
	{
		visitWithVisibility(declaration, declaration.visibility.kind);
	}

	override void visit(AST.ImportStatement statement)
	{
		visitWithVisibility(statement, VisibilityKind.private_);
	}

	override void visit(AST.TemplateDeclaration declaration)
	{
		visitWithVisibility(declaration, declaration.ismixin ? VisibilityKind.public_ : VisibilityKind.private_);
	}

	extern (D) private void visitWithVisibility(Node)(Node node, VisibilityKind visibility)
	{
		const wasVisible = isVisibleOutsideModule;
		isVisibleOutsideModule = visibility >= VisibilityKind.package_;
		super.visit(node);
		isVisibleOutsideModule = wasVisible;
	}

	override void visit(AST.Import imported)
	{

		if (isVisibleOutsideModule)
		{
			return;
		}

		const moduleName = ImportRemovals(this).moduleTokenAt(imported.loc.fileOffset);

		if (moduleName < 0)
		{
			return;
		}

		const statement = ImportRemovals(this).statementContaining(moduleName);
		const colon = ImportTokenScanner.tokenDistance(importTokens[moduleName .. statement.last], TOK.colon);
		const firstBinding = moduleName + colon + 1;
		const ownStart = imported.aliasId ? moduleName - 2 : moduleName;
		const ownEnd = imported.aliases.length
			? ImportRemovals(this).bindingEnd(firstBinding, imported.aliases)
			: moduleName + ImportStatementSpan.ifNegative(
				ImportTokenScanner.tokenDistance(importTokens[moduleName .. statement.last], TOK.comma),
				statement.last - moduleName);
		const isWholeStatement = statement.first == ownStart && statement.last == ownEnd;
		auto statementRemoval = isWholeStatement ? ImportRemovals(this).removalOf(statement) : null;

		if (imported.aliasId)
		{
			importNames ~= ImportedName(importTokens[moduleName - 2], imported.aliases.length
				? [AutoFix.replacement([importTokens[moduleName - 2].start, importTokens[moduleName].start],
					"", FIX_NAME)]
				: statementRemoval);
		}

		const isList = imported.aliases.length > 1;

		if (isList)
		{
			selectiveLists ~= SelectiveList(null, imported.aliasId ? null : statementRemoval);
			selectiveLists[$ - 1].bindings.reserve(imported.aliases.length);
		}

		size_t binding = firstBinding;

		importNames.reserve(importNames.length + imported.aliases.length);

		foreach (index, renamed; imported.aliases)
		{
			const end = binding + (renamed ? 3 : 1);

			if (isList)
			{
				selectiveLists[$ - 1].bindings ~= [importTokens[binding].start, importTokens[end - 1].end];
				importNames ~= ImportedName(importTokens[binding], null,
					cast(ptrdiff_t) selectiveLists.length - 1, index);
			}
			else
				importNames ~= ImportedName(importTokens[binding], imported.aliasId
					? [AutoFix.replacement([importTokens[firstBinding - 2].end, importTokens[end - 1].end],
						"", FIX_NAME)]
					: statementRemoval);

			binding = end + 1;
		}
	}

	override void visit(AST.Module m)
	{
		import std.format : format;

		auto scan = ImportTokenScanner.scanTokens(source);

		if (scan.hidesNames)
		{
			return;
		}

		importTokens = scan.importTokens.data;
		importStatements = scan.importStatements.data;
		super.visit(m);
		ImportRemovals(this).attachListFixes(scan.usedNames);

		foreach (imported; importNames)
		{
			const text = source[imported.name.start .. imported.name.end];

			if (text !in scan.usedNames)
			{
				addErrorMessage([imported.name.start, imported.name.end], KEY, MESSAGE.format(text), imported.fixes);
			}
		}
	}

	private extern (D) static struct ImportRemovals
	{
		UnusedImportsCheck analyzer;

		ptrdiff_t moduleTokenAt(size_t offset)
		{
			foreach (index, token; analyzer.importTokens)
			{
				if (token.start == offset)
				{
					return index;
				}
			}

			return -1;
		}

		ImportStatementSpan statementContaining(size_t tokenIndex)
		{
			foreach (statement; analyzer.importStatements)
			{
				if (statement.contains(tokenIndex))
				{
					return statement;
				}
			}

			assert(0, "Import token has no enclosing statement");
		}

		/// One removal per run of adjacent unused names in each selective list, so no two fixes overlap.
		void attachListFixes(const bool[string] usedNames)
		{

			void attachFixes(size_t listIndex, SelectiveList list)
			{
				auto isUnused = new bool[list.bindings.length];
				auto names = new ImportedName*[list.bindings.length];

				foreach (ref imported; analyzer.importNames)
				{
					if (imported.list == listIndex)
					{
						names[imported.position] = &imported;
						isUnused[imported.position] = analyzer.source[imported.name.start
							.. imported.name.end] !in usedNames;
					}
				}

				foreach (run; SelectiveList.unusedRuns(isUnused))
				{
					AutoFix[] fixes = run[0] == 0 && run[1] == isUnused.length
						? list.wholeRemoval
						: [AutoFix.replacement(run[1] == isUnused.length
							? [list.bindings[run[0] - 1][1], list.bindings[run[1] - 1][1]]
							: [list.bindings[run[0]][0], list.bindings[run[1]][0]], "", FIX_NAME)];
					names[run[0]].fixes = fixes;
				}
			}

			foreach (listIndex, list; analyzer.selectiveLists)
			{
				attachFixes(listIndex, list);
			}
		}

		size_t bindingEnd(size_t firstBinding, ref typeof(AST.Import.aliases) aliases)
		{

			size_t end = firstBinding;

			foreach (renamed; aliases)
			{
				end += renamed ? 4 : 2;
			}

			return end - 1;
		}

		/// Removes a standalone import with its preceding line break so cleanup preserves indentation on the next line.
		AutoFix[] removalOf(ImportStatementSpan statement)
		{
			size_t start = statement.keywordStart;

			while (start > 0 && (analyzer.source[start - 1] == ' ' || analyzer.source[start - 1] == '\t'))
			{
				start--;
			}

			if (start > 0 && analyzer.source[start - 1] != '\n')
			{
				return null;
			}

			import dscanner.analysis.source_range : skipIndentation;

			const end = skipIndentation(analyzer.source, statement.semicolonEnd);

			const isAloneOnLine = end >= analyzer.source.length || analyzer.source[end] == '\n'
				|| analyzer.source[end] == '\r';
			const lineBreak = start >= 2 && analyzer.source[start - 2] == '\r' ? 2 : 1;

			if (isAloneOnLine && start >= lineBreak)
			{
				return [AutoFix.replacement([start - lineBreak, end], "", FIX_NAME)];
			}

			if (end < analyzer.source.length && analyzer.source[end] == '\n')
			{
				return [AutoFix.replacement([start, end + 1], "", FIX_NAME)];
			}

			return [AutoFix.replacement([statement.keywordStart, end], "", FIX_NAME)];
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

	/// The `[first, last)` positions of each run of consecutive `true` values.
	static size_t[2][] unusedRuns(const bool[] isUnused)
	{
		size_t[2][] runs;

		runs.reserve(isUnused.length / 2 + 1);

		foreach (position, unused; isUnused)
		{
			if (!unused)
			{
				continue;
			}

			if (runs.length && runs[$ - 1][1] == position)
			{
				runs[$ - 1][1] = position + 1;
			}
			else
				runs ~= [position, position + 1];
		}

		return runs;
	}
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

	static size_t ifNegative(ptrdiff_t value, size_t fallback)
	{
		return value < 0 ? fallback : value;
	}
}

private struct TokenScan
{
	import std.array : Appender;

	bool hidesNames;
	bool[string] usedNames;
	Appender!(SourceToken[]) importTokens;
	Appender!(ImportStatementSpan[]) importStatements;
}

private struct ImportTokenScanner
{
	static TokenScan scanTokens(const(char)[] source)
	{
		import dscanner.analysis.source_range : tokensFrom;

			TokenScan scan;
		bool isInsideImport;
		auto previous = SourceToken(TOK.semicolon);
		auto beforePrevious = previous;

		foreach (token; tokensFrom(source, 0))
		{
			if (hidesNames(source, beforePrevious, previous, token))
			{
				return TokenScan(hidesNames: true);
			}

			if (previous.value == TOK.import_ && token.value != TOK.leftParenthesis)
			{
				isInsideImport = true;
				scan.importStatements.put(ImportStatementSpan(previous.start, 0, scan.importTokens.data.length));
			}
			else if (token.value == TOK.semicolon && isInsideImport)
			{
				isInsideImport = false;
				scan.importStatements.data[$ - 1].semicolonEnd = token.end;
				scan.importStatements.data[$ - 1].last = scan.importTokens.data.length;
			}

			if (isInsideImport)
			{
				scan.importTokens.put(token);
			}
			else if (token.value == TOK.identifier)
			{
				scan.usedNames[source[token.start .. token.end].idup] = true;
			}
			else if (token.value == TOK.foreach_ || token.value == TOK.foreach_reverse_)
			{
				markRangePrimitives(scan.usedNames);
			}

			beforePrevious = previous;
			previous = token;
		}

		return scan;
	}

	static ptrdiff_t tokenDistance(const(SourceToken)[] tokens, TOK value)
	{
		foreach (index, token; tokens)
		{
			if (token.value == value)
			{
				return index;
			}
		}

		return -1;
	}

	static bool hidesNames(const(char)[] source, SourceToken beforePrevious, SourceToken previous, SourceToken token)
	{
		import std.algorithm.searching : canFind;

		const isStringMixin = previous.value == TOK.mixin_ && token.value == TOK.leftParenthesis;
		const isTraits = beforePrevious.value == TOK.traits && previous.value == TOK.leftParenthesis;
		const isMemberLookup = isTraits && memberLookupTraits.canFind(source[token.start .. token.end]);
		return isStringMixin || isMemberLookup || token.value == TOK.interpolated;
	}
}

/// `foreach` calls these implicitly, so an import of them is a use.
private void markRangePrimitives(ref bool[string] usedNames)
{
	foreach (name; rangePrimitives)
	{
		usedNames[name] = true;
	}
}

private immutable rangePrimitives = ["empty", "front", "popFront", "back", "popBack"];

/// Traits that name a symbol through a string.
private immutable memberLookupTraits = ["getMember", "hasMember", "getOverloads",
	"getVirtualMethods", "getVirtualFunctions"];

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

unittest
{
	import dscanner.analysis.config : Check, disabledConfig;
	import dscanner.analysis.helpers : singleFixesApplied = withSingleFixesApplied;

	auto config = disabledConfig();
	config.unused_imports_check = Check.enabled;
	string withSingleFixesApplied(string code) => singleFixesApplied(code, config);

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
