module dscanner.analysis.explicit_return_type;

import dscanner.analysis.base;
import dmd.astenums : STC;

/**
 * Checks for `auto` return types on functions whose return type can be named.
 *
 * Function templates, function literals, `auto ref` returns, Voldemort types and
 * returns built from template instances (such as range pipelines) are not reported.
 */
extern (C++) class ExplicitReturnTypeCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"explicit_return_type_check";

	enum string KEY = "dscanner.style.explicit_return_type";
	enum string MESSAGE = "Function `%s` infers its return type; name the type instead of `auto`.";

	private size_t templateDepth;
	private bool returnsValue;
	private bool hasUnnameableReturn;
	private bool isTracking;
	private bool sawTemplateInstance;
	private string[] templatedLocals;

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.TemplateDeclaration templ)
	{
		templateDepth++;
		super.visit(templ);
		templateDepth--;
	}

	override void visit(AST.FuncLiteralDeclaration literal)
	{
		const enclosingReturnsValue = returnsValue;
		const enclosingUnnameable = hasUnnameableReturn;
		super.visit(literal);
		returnsValue = enclosingReturnsValue;
		hasUnnameableReturn = enclosingUnnameable;
	}

	override void visit(AST.FuncDeclaration func)
	{
		const enclosingReturnsValue = returnsValue;
		const enclosingUnnameable = hasUnnameableReturn;
		auto enclosingLocals = templatedLocals;
		returnsValue = false;
		hasUnnameableReturn = false;
		templatedLocals = null;

		super.visit(func);

		if (isReported(func))
		{
			reportAuto(func);
		}

		returnsValue = enclosingReturnsValue;
		hasUnnameableReturn = enclosingUnnameable;
		templatedLocals = enclosingLocals;
	}

	override void visit(AST.ReturnStatement statement)
	{
		import std.algorithm.searching : canFind;

		returnsValue = returnsValue || statement.exp !is null;

		auto identifier = statement.exp ? statement.exp.isIdentifierExp() : null;
		const returnsTemplatedLocal = identifier !is null
			&& templatedLocals.canFind(identifier.ident.toString().idup);

		hasUnnameableReturn = hasUnnameableReturn || returnsTemplatedLocal || usesTemplateInstance(statement);
	}

	override void visit(AST.VarDeclaration declaration)
	{
		if (usesTemplateInstance(declaration))
		{
			templatedLocals ~= declaration.ident.toString().idup;
		}
	}

	override void visit(AST.DotTemplateInstanceExp instance)
	{
		sawTemplateInstance = sawTemplateInstance || isTracking;
		super.visit(instance);
	}

	override void visit(AST.ScopeExp scopeExp)
	{
		sawTemplateInstance = sawTemplateInstance || (isTracking && scopeExp.sds.isTemplateInstance() !is null);
		super.visit(scopeExp);
	}

	extern (D) private bool usesTemplateInstance(Node)(Node node)
	{
		const enclosingTracking = isTracking;
		const enclosingSaw = sawTemplateInstance;
		isTracking = true;
		sawTemplateInstance = false;

		super.visit(node);
		const found = sawTemplateInstance;

		isTracking = enclosingTracking;
		sawTemplateInstance = enclosingSaw;

		return found;
	}

	override void visit(AST.StructDeclaration aggregate)
	{
		hasUnnameableReturn = true;
		super.visit(aggregate);
	}

	override void visit(AST.ClassDeclaration aggregate)
	{
		hasUnnameableReturn = true;
		super.visit(aggregate);
	}

	extern (D) private bool isReported(AST.FuncDeclaration func)
	{
		const isAuto = (func.storage_class & STC.auto_) != 0;
		auto functionType = func.type ? func.type.isTypeFunction() : null;
		const isAutoRef = (func.storage_class & (STC.autoref | STC.ref_)) != 0
			|| (functionType !is null && functionType.isRef);

		return isAuto && !isAutoRef && templateDepth == 0 && func.fbody !is null
			&& returnsValue && !hasUnnameableReturn;
	}

	extern (D) private void reportAuto(AST.FuncDeclaration func)
	{
		import std.format : format;
		import std.string : lastIndexOf;

		const autoStart = source[0 .. func.loc.fileOffset].lastIndexOf("auto");
		addErrorMessage([autoStart, autoStart + "auto".length], KEY, MESSAGE.format(func.ident.toString()));
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.explicit_return_type_check = Check.enabled;

	assertAnalyzerWarnings(q{
		int count() { return 1; }
	}c, sac);

	assertAnalyzerWarnings(q{
		auto first()(int[] values) { return values[0]; }
		auto second(T)(T[] values) { return values[1]; }
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Box(T)
		{
			T value;
			auto get() { return value; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int[] doubled(int[] values)
		{
			int[] result;
			foreach (value; values)
				result ~= (() { return value * 2; })();
			return result;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		auto ref front(int[] values) { return values[0]; }
	}c, sac);

	assertAnalyzerWarnings(q{
		auto counter()
		{
			struct Counter { int value; }
			return Counter(1);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		auto positives(int[] values) { return values.filter!(value => value > 0); }
		auto names(string[] values) { return map!(value => value)(values); }
	}c, sac);

	assertAnalyzerWarnings(q{
		auto evens(int[] values)
		{
			auto result = values.filter!(value => value % 2 == 0);
			return result;
		}

		auto lines(string fileName)
		{
			auto range = File(fileName).byLine;
			auto wrapped = LineRange!(typeof(range))(range);
			return wrapped;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		auto log() { writeln("done"); }
		auto stop() { return; }
	}c, sac);

	assertAnalyzerWarnings(q{
		auto count() { return 1; } /+
		^^^^ [warn]: Function `count` infers its return type; name the type instead of `auto`. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		class Store
		{
			auto size() { return items.length; } /+
			^^^^ [warn]: Function `size` infers its return type; name the type instead of `auto`. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		auto outer() /+
		^^^^ [warn]: Function `outer` infers its return type; name the type instead of `auto`. +/
		{
			auto inner() { return 2; } /+
			^^^^ [warn]: Function `inner` infers its return type; name the type instead of `auto`. +/
			return inner() + 1;
		}
	}c, sac);

	stderr.writeln("Unittest for ExplicitReturnTypeCheck passed.");
}
