module dscanner.analysis.member_chain;

import dscanner.analysis.base;
import dscanner.analysis.source_range : balancedEnd, extentOf, findToken, tokenAfter;
import dmd.tokens : TOK;
import dmd.visitor;
import dmd.visitor.transitive;
import std.algorithm.comparison : max;
import std.format : format;

/// Checks for member access chains with more than a configurable number of dots
extern (C++) class MemberChainCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"member_chain_check";

	enum string KEY = "dscanner.style.member_chain";
	enum string MESSAGE = "Member chain has %s links; the maximum is %s.";
	enum string ARGUMENT_MESSAGE = "Member chain broken across lines inside call arguments; extract a named local.";

	immutable int maxLinks;
	private string[] valueSteps;
	private string[][] importedModules;
	private int argumentDepth;

	extern (D) this(string fileName, bool skipTests = false, int maxLinks = 2, string valueSteps = "")
	{
		import std.algorithm.iteration : filter, map, splitter;
		import std.array : array;
		import std.string : strip;

		super(fileName, skipTests);
		this.maxLinks = maxLinks;
		this.valueSteps = valueSteps.splitter(',').map!strip.filter!"a.length".array;
	}

	override void visit(AST.Module mod)
	{
		auto collector = new ScopeImportCollector!AST;
		mod.accept(collector);
		importedModules = collector.modules;
		super.visit(mod);
	}

	override void visitFuncBody(AST.FuncDeclaration func)
	{
		const outerArgumentDepth = argumentDepth;
		argumentDepth = 0;
		withScopeImports(func.fbody, () => super.visitFuncBody(func));
		argumentDepth = outerArgumentDepth;
	}

	override void visit(AST.ScopeStatement block)
	{
		withScopeImports(block.statement, () => super.visit(block));
	}

	extern (D) private void withScopeImports(AST.Statement scopeBody, scope void delegate() visitScope)
	{
		auto collector = new ScopeImportCollector!AST;

		if (scopeBody !is null)
		{
			scopeBody.accept(collector);
		}

		auto enclosingImports = importedModules;
		importedModules = enclosingImports ~ collector.modules;
		visitScope();
		importedModules = enclosingImports;
	}

	override void visit(AST.DotIdExp chain)
	{
		checkChain(chain, 0);
	}

	override void visit(AST.CallExp call)
	{
		auto callee = call.e1.isDotIdExp();

		if (callee is null)
		{
			call.e1.accept(this);
			return visitArguments(call);
		}

		checkChain(callee, 1);
		visitArguments(call);
	}

	extern (D) private void visitArguments(AST.CallExp call)
	{
		argumentDepth++;

		foreach (argument; call.arguments ? (*call.arguments)[] : null)
		{
			argument.accept(this);
		}

		argumentDepth--;
	}

	/// A chain broken one step per line reads as a pipeline, so each line is measured on its own
	extern (D) private void checkChain(AST.DotIdExp chain, int calledLinks)
	{
		import std.algorithm.searching : any, canFind, maxElement;

		const startsLine = linksStartingLine(chain);
		const names = linkNames(chain);
		int[] lineLinks = [0];

		foreach (index, name; names)
		{
			if (startsLine[index])
			{
				lineLinks ~= 0;
			}

			if (!valueSteps.canFind(name))
			{
				lineLinks[$ - 1]++;
			}
		}

		if (valueSteps.canFind(names[$ - 1]))
		{
			calledLinks = 0;
		}

		string[] identifiers;
		AST.Expression root = chain;

		for (; root.isDotIdExp() !is null; root = root.isDotIdExp().e1)
		{
			identifiers = root.isDotIdExp().ident.toString().idup ~ identifiers;
		}

		if (auto rootIdentifier = root.isIdentifierExp())
		{
			identifiers = rootIdentifier.ident.toString().idup ~ identifiers;
		}

		// dmd parses a parenthesized `(a.b)` receiver as a type
		if (auto rootType = root.isTypeExp() ? root.isTypeExp().type.isTypeIdentifier() : null)
		{
			string[] typeIdentifiers = [rootType.ident.toString().idup];

			foreach (member; rootType.idents[])
			{
				typeIdentifiers ~= member.toString().idup;
			}

			lineLinks[0] += cast(int) rootType.idents.length;
			identifiers = typeIdentifiers ~ identifiers;
		}

		const startsWithReceiver = root.isThisExp() !is null || root.isSuperExp() !is null;
		lineLinks[0] -= (startsWithReceiver ? 1 : 0) + cast(int) importedPrefixLength(importedModules, identifiers);
		lineLinks[$ - 1] -= calledLinks;
		const links = max(0, lineLinks.maxElement);

		if (links > maxLinks)
		{
			addErrorMessage(chainExtent(chain), KEY, format!MESSAGE(links, maxLinks));
		}

		if (argumentDepth > 0 && names.length > 1 && startsLine.any)
		{
			addErrorMessage(receiverExtent(root), KEY, ARGUMENT_MESSAGE);
		}

		root.accept(this);
	}

	/// Names of the links of `chain`, from the root outwards
	extern (D) private static string[] linkNames(AST.DotIdExp chain)
	{
		string[] names;

		for (AST.Expression link = chain; link.isDotIdExp() !is null; link = link.isDotIdExp().e1)
		{
			names = link.isDotIdExp().ident.toString().idup ~ names;
		}

		return names;
	}

	/// Whether the dot of each link, from the root outwards, is the first token on its line
	extern (D) private bool[] linksStartingLine(AST.DotIdExp chain)
	{
		AST.Expression[] links;
		AST.Expression root = chain;

		for (; root.isDotIdExp() !is null; root = root.isDotIdExp().e1)
		{
			links ~= root;
		}

		bool[] startsLine;
		size_t end = receiverExtent(root)[1];

		foreach_reverse (link; links)
		{
			const dot = findToken(source, end, TOK.dot).start;
			startsLine ~= isFirstOnLine(source, dot);
			end = tokenAfter(source, dot).end;
		}

		return startsLine;
	}

	/// Extent of `chain`, found by one walk from its root instead of a recursive walk per link
	extern (D) private size_t[2] chainExtent(AST.DotIdExp chain)
	{
		AST.Expression[] links;
		AST.Expression root = chain;

		for (; root.isDotIdExp() !is null; root = root.isDotIdExp().e1)
		{
			links ~= root;
		}

		const rootExtent = receiverExtent(root);
		size_t end = rootExtent[1];

		foreach_reverse (link; links)
		{
			end = tokenAfter(source, findToken(source, end, TOK.dot).start).end;
		}

		return [rootExtent[0], end];
	}

	/// A call receiver is measured through its callee chain, as `extentOf` would walk that chain once per link
	extern (D) private size_t[2] receiverExtent(AST.Expression receiver)
	{
		auto call = receiver.isCallExp();
		auto callee = call is null ? null : call.e1.isDotIdExp();

		if (callee is null)
		{
			return extentOf(source, receiver);
		}

		const calleeExtent = chainExtent(callee);
		const opening = findToken(source, calleeExtent[1], TOK.leftParenthesis).start;
		return [calleeExtent[0], balancedEnd(source, calleeExtent[0], opening)];
	}
}

/// Imports of one scope, leaving out those local to the functions and blocks nested in it
extern (C++) private class ScopeImportCollector(AST) : ImportedModuleCollector!AST
{
	alias visit = ImportedModuleCollector!AST.visit;

	override void visit(AST.FuncDeclaration) {}

	override void visit(AST.ScopeStatement) {}

	override void visit(AST.TemplateDeclaration declaration)
	{
		if (!isEponymousFunction(declaration))
		{
			super.visit(declaration);
		}
	}

	private static bool isEponymousFunction(AST.TemplateDeclaration declaration)
	{
		if (declaration.members is null || declaration.members.length != 1)
		{
			return false;
		}

		auto member = (*declaration.members)[0];
		return member.ident == declaration.ident && member.isFuncDeclaration() !is null;
	}
}

/// Whether only spaces and tabs come between the start of the line and `offset`
private bool isFirstOnLine(const(char)[] source, size_t offset)
{
	import std.algorithm.searching : all;
	import std.string : lastIndexOf;

	const lineStart = source[0 .. offset].lastIndexOf('\n') + 1;
	return source[lineStart .. offset].all!(character => character == ' ' || character == '\t' || character == '\r');
}

/// Number of leading identifiers of the longest imported module path that starts `identifiers`
private size_t importedPrefixLength(const string[][] importedModules, const string[] identifiers)
{
	import std.algorithm.searching : startsWith;

	size_t longest;

	foreach (importedModule; importedModules)
	{
		if (importedModule.length > longest && identifiers.startsWith(importedModule))
		{
			longest = importedModule.length;
	}
		}

	return longest;
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.member_chain_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			a.b.c.d; /+
			^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			call(a.b.c.d); /+
			     ^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			this.a.b.c;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			query.exec.array.length.should.equal(0); /+
			^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Member chain has 4 links; the maximum is 2. +/
		}
	}c, sac);

	sac.member_chain_value_steps = "exec,array,front,length,empty";

	assertAnalyzerWarnings(q{
		void test()
		{
			auto storedItem = operationContext.query.exec.front;
			query.exec.array.length.should.equal(0);
			auto first = operationContext.query.exec.front();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto value = Lazy!Type(operationContext /+
			                       ^^^^^^^^^^^^^^^^ [warn]: Member chain broken across lines inside call arguments; extract a named local. +/
				.query
				.items, resolver);
			expect(response.should.equal(`{"a": 1}`
				.parseJsonString));
		}
	}c, sac);

	sac.member_chain_value_steps = "";

	assertAnalyzerWarnings(q{
		void test()
		{
			query
				.exec
				.array
				.length
				.should.equal(0);
			items.map!(item => item.name)
				.filter!(name => name.length)
				.array;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			this.a.b.c.d; /+
			^^^^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			super.a.b.c;
			super.a.b.c.d; /+
			^^^^^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			foo(a.b.c.d).x; /+
			    ^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			a.b().c.d;
			a.b.c().d.e;
			a.b().c().d.e;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			a.b.c.d();
			std.stdio.writeln(x);
			std.algorithm.searching.canFind(x);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			a.b;
			a.b.c;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto sum = a.b.c + a.b.c;
			call(a.b.c, a.b.c);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto result = arr.filter!(x => x).map!(y => y).array;
			auto count = arr.filter!(x => x.a).map!(y => y.b).array.length;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		module a.b.c.d.e;
		import std.algorithm.searching;
		import std.algorithm.searching : canFind;
		import a.b.c.d.e : f;
		void test()
		{
			std.datetime.SysTime time;
			std.datetime.systime.SysTime[] times;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			a.b[0].c.d;
			a.b.c[0].d;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			a.b.c.d[0]; /+
			^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
			a.b[0].c.d.e; /+
			^^^^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			a.b.c.d = 1; /+
			^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
			auto value = a.b.c.d; /+
			             ^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a.b.c.d) {} /+
			    ^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
			while (e.f.g.h) {} /+
			       ^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			a.b.c.d.e; /+
			^^^^^^^^^ [warn]: Member chain has 4 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			a.b.c.d.e(); /+
			^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
			a.b().c.d.e; /+
			^^^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class C { void m() {} void f() { this.m(); } }
	}c, sac);

	assertAnalyzerWarnings(q{
		import std.stdio;
		void f() { std.stdio.writeln(); }
	}c, sac);

	assertAnalyzerWarnings(q{
		void f() { std.stdio.writeln(); }
	}c, sac);

	assertAnalyzerWarnings(q{
		void load() { import std; }
		struct S { S* b; }
		void f(S std)
		{
			auto p = std.b.b.b; /+
			         ^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void outer()
		{
			import std.datetime.systime;
			void inner() { auto latest = std.datetime.systime.SysTime.max; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct S { S* b; }
		void f(S x)
		{
			auto p = (x.b).b.b; /+
			         ^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct S { S* b; }
		void f(S x)
		{
			auto p = x.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b.b; /+
			         ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Member chain has 44 links; the maximum is 2. +/
		}
	}c, sac);

	StaticAnalysisConfig lenient = disabledConfig();
	lenient.member_chain_check = Check.enabled;
	lenient.max_member_chain = 3;

	assertAnalyzerWarnings(q{
		void test()
		{
			a.b.c.d;
			this.a.b.c.d;
			a.b.c.d.e; /+
			^^^^^^^^^ [warn]: Member chain has 4 links; the maximum is 3. +/
		}
	}c, lenient);

	StaticAnalysisConfig strict = disabledConfig();
	strict.member_chain_check = Check.enabled;
	strict.max_member_chain = 0;

	assertAnalyzerWarnings(q{
		void test()
		{
			a;
			a.b; /+
			^^^ [warn]: Member chain has 1 links; the maximum is 0. +/
			this.a;
			a.b();
		}
	}c, strict);

	assertAnalyzerWarnings(q{
		void test()
		{
			call(a.b.c.d, /+
			     ^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
				e.f.g.h); /+
				^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	// without an import naming the module, `std.datetime.systime.SysTime.max` is a plain field chain
	assertAnalyzerWarnings(q{
		void test()
		{
			auto latest = std.datetime.systime.SysTime.max; /+
			              ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Member chain has 4 links; the maximum is 2. +/
			auto named = Color.red;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import std.datetime.systime;

		void test()
		{
			auto latest = std.datetime.systime.SysTime.max;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import std.datetime;

		void test()
		{
			auto latest = std.datetime.systime.SysTime.max;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto latest = std.datetime.systime.SysTime.max;
		}

		import std.datetime.systime;
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			import std.datetime.systime;
			auto latest = std.datetime.systime.SysTime.max;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		static import std.datetime.systime;

		void test()
		{
			auto latest = std.datetime.systime.SysTime.max;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import std.datetime.systime : SysTime;
		import io = std.stdio;

		void test()
		{
			auto latest = std.datetime.systime.SysTime.max;
			auto output = std.stdio.File.stdout.name;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import std.datetime;
		import std.datetime.systime;

		void test()
		{
			auto latest = std.datetime.systime.SysTime.max.a;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import a.b;

		void test()
		{
			a.b.c.d.e.f; /+
			^^^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import foo.ba;

		void test()
		{
			foo.bar.c.d.e; /+
			^^^^^^^^^^^^^ [warn]: Member chain has 4 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import std.datetime.systime;

		void test()
		{
			order.customer.address.city; /+
			^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void load(T)() { import std; }
		struct S { S* b; }
		void f(S std)
		{
			auto p = std.b.b.b; /+
			         ^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct S { S* b; }
		void f(S std)
		{
			{ import std; }
			auto p = std.b.b.b; /+
			         ^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct S { S* next; S* get() { return next; } }
		void f(S* x)
		{
			auto p = x.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.next.get().next.next.next; /+
			         ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Member chain has 27 links; the maximum is 2.
			         ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
		}
	}c, sac);
}
