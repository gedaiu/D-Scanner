module dscanner.analysis.raw_loop;

import dscanner.analysis.base;
import dscanner.analysis.config : RAW_LOOP_FUNCTIONS;

/// Checks for range algorithms called with a lambda, such as `.map!` or `.filter!`, that a plain loop can replace
extern (C++) class RawLoopCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"raw_loop_check";

	enum string KEY = "dscanner.performance.raw_loop";
	enum string MESSAGE = "`%s!` wraps a lambda in a range; write a plain loop instead.";
	private string[] functions;

	extern (D) this(string fileName, bool skipTests = false, string functions = RAW_LOOP_FUNCTIONS)
	{
		import std.algorithm.iteration : filter, map, splitter;
		import std.array : array;
		import std.string : strip;

		super(fileName, skipTests);
		this.functions = functions.splitter(',').map!(name => name.strip).filter!(name => name.length > 0).array;
	}

	override void visit(AST.DotTemplateInstanceExp call)
	{
		import dscanner.analysis.source_range : extentOf, findIdentifier;

		const name = call.ti.name.toString();

		if (isListed(name))
		{
			report(findIdentifier(source, extentOf(source, call.e1)[1], name).start, name);
		}

		super.visit(call);
	}

	override void visit(AST.ScopeExp scope_)
	{
		auto instance = scope_.sds is null ? null : scope_.sds.isTemplateInstance();

		if (instance !is null && isListed(instance.name.toString()))
		{
			report(scope_.loc.fileOffset, instance.name.toString());
		}

		super.visit(scope_);
	}

	extern (D) private bool isListed(const(char)[] name)
	{
		import std.algorithm.searching : canFind;

		return functions.canFind(name);
	}

	extern (D) private void report(size_t offset, const(char)[] name)
	{
		import std.format : format;

		addErrorMessage([offset, offset + name.length], KEY, MESSAGE.format(name));
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.raw_loop_check = Check.enabled;
	sac.raw_loop_functions = RAW_LOOP_FUNCTIONS;

	assertAnalyzerWarnings(q{
		void test(int[] values)
		{
			auto doubled = values.map!(value => value * 2); /+
			                      ^^^ [warn]: `map!` wraps a lambda in a range; write a plain loop instead. +/
			auto positive = filter!(value => value > 0)(values); /+
			                ^^^^^^ [warn]: `filter!` wraps a lambda in a range; write a plain loop instead. +/
			values.each!(value => use(value)); /+
			       ^^^^ [warn]: `each!` wraps a lambda in a range; write a plain loop instead. +/
			auto sorted = values.sort!"a > b";
			auto found = values.canFind(3);
			foreach (value; values)
				use(value);
		}
	}c, sac);

	StaticAnalysisConfig onlyMap = sac;
	onlyMap.raw_loop_functions = "map";

	assertAnalyzerWarnings(q{
		void test(int[] values)
		{
			values.each!(value => use(value));
		}
	}c, onlyMap);
}
