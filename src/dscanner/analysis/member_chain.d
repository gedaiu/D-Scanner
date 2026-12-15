module dscanner.analysis.member_chain;

import dscanner.analysis.base;
import dscanner.analysis.source_range : extentOf;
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

	immutable int maxLinks;
	private string[][] importedModules;

	extern (D) this(string fileName, bool skipTests = false, int maxLinks = 2)
	{
		super(fileName, skipTests);
		this.maxLinks = maxLinks;
	}

	override void visit(AST.Module mod)
	{
		auto collector = new ImportedModuleCollector!AST;
		mod.accept(collector);
		importedModules = collector.modules;
		super.visit(mod);
	}

	override void visit(AST.DotIdExp chain)
	{
		checkChain(chain, 0);
	}

	override void visit(AST.CallExp call)
	{
		auto callee = call.e1.isDotIdExp();
		if (callee is null)
			return super.visit(call);

		checkChain(callee, 1);
		foreach (argument; call.arguments ? (*call.arguments)[] : null)
			argument.accept(this);
	}

	extern (D) private void checkChain(AST.DotIdExp chain, int calledLinks)
	{
		int dots;
		string[] identifiers;
		AST.Expression root = chain;
		for (; root.isDotIdExp() !is null; root = root.isDotIdExp().e1)
		{
			dots++;
			identifiers = root.isDotIdExp().ident.toString().idup ~ identifiers;
		}
		if (auto rootIdentifier = root.isIdentifierExp())
			identifiers = rootIdentifier.ident.toString().idup ~ identifiers;

		const startsWithReceiver = root.isThisExp() !is null || root.isSuperExp() !is null;
		const links = max(0, dots - calledLinks - (startsWithReceiver ? 1 : 0) - importedPrefixLength(importedModules, identifiers));
		if (links > maxLinks)
			addErrorMessage(extentOf(source, chain), KEY, format!MESSAGE(links, maxLinks));
		root.accept(this);
	}
}

extern (C++) private class ImportedModuleCollector(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	string[][] modules;

	override void visit(AST.Import imported)
	{
		string[] path;
		foreach (package_; imported.packages)
			path ~= package_.toString().idup;
		modules ~= path ~ imported.id.toString().idup;
	}
}

/// Number of leading identifiers of the longest imported module path that starts `identifiers`
private size_t importedPrefixLength(const string[][] importedModules, const string[] identifiers)
{
	import std.algorithm.searching : startsWith;

	size_t longest;
	foreach (importedModule; importedModules)
		if (importedModule.length > longest && identifiers.startsWith(importedModule))
			longest = importedModule.length;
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
}
