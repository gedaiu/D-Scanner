module dscanner.analysis.member_chain;

import dscanner.analysis.base;
import dscanner.analysis.source_range : balancedEnd, extentOf, findToken, tokenAfter;
import dmd.tokens : TOK;
import dmd.visitor;
import dmd.visitor.transitive;
import std.algorithm.comparison : max;
import std.format : format;

/// Checks for member access chains with more than a configurable number of dots
extern (C++) final class MemberChainCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"member_chain_check";

	enum string KEY = "dscanner.style.member_chain";
	enum string MESSAGE = "Member chain has %s links; the maximum is %s.";
	enum string ARGUMENT_MESSAGE = "Member chain broken across lines inside call arguments; extract a named local.";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, int maxLinks = 2, string valueSteps = "")
	{

		super(fileName, testCode);
		policy = ChainPolicy(configuredNames(valueSteps), maxLinks);
	}

	override void visit(AST.Module mod)
	{
		auto collector = new ScopeImportCollector!AST;
		mod.accept(collector);
		scopeImports.importedModules = collector.modules;
		super.visit(mod);
	}

	override void visitFuncBody(AST.FuncDeclaration func)
	{
		const outerArgumentDepth = argumentsScope.argumentDepth;
		argumentsScope.argumentDepth = 0;
		scopeImports.withScopeImports(func.fbody, () => super.visitFuncBody(func));
		argumentsScope.argumentDepth = outerArgumentDepth;
	}

	override void visit(AST.ScopeStatement block)
	{
		scopeImports.withScopeImports(block.statement, () => super.visit(block));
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
			return argumentsScope.visitArguments(call, this);
		}

		checkChain(callee, 1);
		argumentsScope.visitArguments(call, this);
	}

	/// A chain broken one step per line reads as a pipeline, so each line is measured on its own
	extern (D) private void checkChain(AST.DotIdExp chain, int calledLinks)
	{
		import std.algorithm.searching : any, canFind, maxElement;

		const names = ChainExpression(source).linkNames(chain);
		int[] lineLinks = [0];

		lineLinks.reserve(names.length + 1);

		const startsLine = ChainExpression(source).linksStartingLine(chain);

		foreach (index, name; names)
		{
			if (startsLine[index])
			{
				lineLinks ~= 0;
			}

			if (!policy.valueSteps.canFind(name))
			{
				lineLinks[$ - 1]++;
			}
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

			typeIdentifiers.reserve(rootType.idents.length + 1);

			foreach (member; rootType.idents[])
			{
				typeIdentifiers ~= member.toString().idup;
			}

			lineLinks[0] += cast(int) rootType.idents.length;
			identifiers = typeIdentifiers ~ identifiers;
		}

		const startsWithReceiver = root.isThisExp() !is null || root.isSuperExp() !is null;
		lineLinks[0] -= (startsWithReceiver ? 1 : 0) + cast(int) importedPrefixLength(scopeImports.importedModules,
			identifiers);
		const terminalCalls = policy.valueSteps.canFind(names[$ - 1]) ? 0 : calledLinks;
		lineLinks[$ - 1] -= terminalCalls;
		const links = max(0, lineLinks.maxElement);

		if (links > policy.maxLinks)
		{
			addErrorMessage(ChainExpression(source).chainExtent(chain), KEY, format!MESSAGE(links, policy.maxLinks));
		}

		if (argumentsScope.argumentDepth > 0 && names.length > 1 && startsLine.any)
		{
			addErrorMessage(ChainExpression(source).receiverExtent(root), KEY, ARGUMENT_MESSAGE);
		}

		root.accept(this);
	}

	private static struct ChainPolicy
	{
		string[] valueSteps;
		int maxLinks;
	}

	ChainPolicy policy;

	private extern (D) static struct ChainExpression
	{
		const(char)[] source;

		/// Names of the links of `chain`, from the root outwards
		static string[] linkNames(AST.DotIdExp chain)
		{
			string[] names;

			for (AST.Expression link = chain; link.isDotIdExp() !is null; link = link.isDotIdExp().e1)
			{
				names = link.isDotIdExp().ident.toString().idup ~ names;
			}

			return names;
		}

		static AST.Expression chainRoot(AST.Expression chain, out size_t linkCount)
		{
			auto root = chain;

			for (; root.isDotIdExp() !is null; root = root.isDotIdExp().e1)
			{
				linkCount++;
			}

			return root;
		}

		/// Whether the dot of each link, from the root outwards, is the first token on its line
		bool[] linksStartingLine(AST.DotIdExp chain)
		{
			size_t linkCount;
			auto root = chainRoot(chain, linkCount);

			bool[] startsLine;
			startsLine.reserve(linkCount);
			size_t end = receiverExtent(root)[1];

			foreach (_; 0 .. linkCount)
			{
				const dot = findToken(source, end, TOK.dot).start;
				startsLine ~= ChainExpression.isFirstOnLine(source, dot);
				end = tokenAfter(source, dot).end;
			}

			return startsLine;
		}

		/// Extent of `chain`, found by one walk from its root instead of a recursive walk per link
		size_t[2] chainExtent(AST.DotIdExp chain)
		{
			size_t linkCount;
			auto root = chainRoot(chain, linkCount);

			const rootExtent = receiverExtent(root);
			size_t end = rootExtent[1];

			foreach (_; 0 .. linkCount)
			{
				end = tokenAfter(source, findToken(source, end, TOK.dot).start).end;
			}

			return [rootExtent[0], end];
		}

		/// A call receiver is measured through its callee chain, as `extentOf` would walk that chain once per link
		size_t[2] receiverExtent(AST.Expression receiver)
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

		/// Whether only spaces and tabs come between the start of the line and `offset`
		static bool isFirstOnLine(const(char)[] source, size_t offset)
		{
			import std.string : lastIndexOf;

			const lineStart = source[0 .. offset].lastIndexOf('\n') + 1;

			foreach (character; source[lineStart .. offset])
			{
				if (character != ' ' && character != '\t' && character != '\r')
				{
					return false;
				}
			}

			return true;
		}
	}

	private extern (D) static struct ScopeImports
	{
		string[][] importedModules;

		void withScopeImports(AST.Statement scopeBody, scope void delegate() visitScope)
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
	}

	ScopeImports scopeImports;

	private extern (D) static struct ScopedArguments
	{
		int argumentDepth;

		void visitArguments(AST.CallExp call, MemberChainCheck visitor)
		{
			argumentDepth++;

			foreach (argument; call.arguments ? (*call.arguments)[] : null)
			{
				argument.accept(visitor);
			}

			argumentDepth--;
		}
	}

	ScopedArguments argumentsScope;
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
	import std.array : replicate;
	import dmd.astcodegen : ASTCodegen;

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
			                       ^^^^^^^^^^^^^^^^ [warn]: %s +/
				.query
				.items, resolver);
			expect(response.should.equal(`{"a": 1}`
				.parseJsonString));
		}
	}c.format(
		MemberChainCheck!ASTCodegen.ARGUMENT_MESSAGE,
	), sac);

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
			         %s [warn]: %s +/
		}
	}c.format(
		"^".replicate(89),
		MemberChainCheck!ASTCodegen.MESSAGE.format("44", "2"),
	), sac);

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
			auto p = x%s.get().next.next.next; /+
			         %s [warn]: %s
			         %s [warn]: %s +/
		}
	}c.format(
		".next".replicate(27),
		"^".replicate(140),
		MemberChainCheck!ASTCodegen.MESSAGE.format("27", "2"),
		"^".replicate(157),
		MemberChainCheck!ASTCodegen.MESSAGE.format("3", "2"),
	), sac);
}
