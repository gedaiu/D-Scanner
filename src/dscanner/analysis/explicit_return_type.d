module dscanner.analysis.explicit_return_type;

import dscanner.analysis.base;
import dmd.astenums : STC;

/// Flags inferred return types when the function has a concrete, nameable return type.
extern (C++) final class ExplicitReturnTypeCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"explicit_return_type_check";

	enum string KEY = "dscanner.style.explicit_return_type";
	enum string MESSAGE = "Function `%s` infers its return type; name the type instead of `auto`.";

	size_t templateDepth;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.TemplateDeclaration templ)
	{
		templateDepth++;
		super.visit(templ);
		templateDepth--;
	}

	override void visit(AST.FuncLiteralDeclaration literal)
	{
		const enclosingReturnsValue = inference.returnsValue;
		const enclosingUnnameable = inference.hasUnnameableReturn;
		super.visit(literal);
		inference.returnsValue = enclosingReturnsValue;
		inference.hasUnnameableReturn = enclosingUnnameable;
	}

	override void visit(AST.FuncDeclaration func)
	{
		const enclosingReturnsValue = inference.returnsValue;
		scope (success) inference.returnsValue = enclosingReturnsValue;
		const enclosingUnnameable = inference.hasUnnameableReturn;
		scope (success) inference.hasUnnameableReturn = enclosingUnnameable;
		auto enclosingLocals = inference.templatedLocals;
		scope (success) inference.templatedLocals = enclosingLocals;
		inference.returnsValue = false;
		inference.hasUnnameableReturn = false;
		inference.templatedLocals = null;

		super.visit(func);

		if (ReturnTypeDiagnostic(this).isReported(func))
		{
			ReturnTypeDiagnostic(this).reportAuto(func);
		}

	}

	override void visit(AST.ReturnStatement statement)
	{
		import std.algorithm.searching : canFind;

		inference.returnsValue = inference.returnsValue || statement.exp !is null;

		auto identifier = statement.exp ? statement.exp.isIdentifierExp() : null;
		const returnsTemplatedLocal = identifier !is null
			&& inference.templatedLocals.canFind(identifier.ident.toString().idup);

		inference.hasUnnameableReturn = inference.hasUnnameableReturn || returnsTemplatedLocal
			|| usesTemplateInstance(statement);
	}

	override void visit(AST.VarDeclaration declaration)
	{
		if (!usesTemplateInstance(declaration))
		{
			return;
		}

		inference.templatedLocals ~= declaration.ident.toString().idup;
	}

	override void visit(AST.DotTemplateInstanceExp instance)
	{
		inference.sawTemplateInstance = inference.sawTemplateInstance || inference.isTracking;
		super.visit(instance);
	}

	override void visit(AST.ScopeExp scopeExp)
	{
		inference.sawTemplateInstance = inference.sawTemplateInstance || (inference.isTracking
			&& scopeExp.sds.isTemplateInstance() !is null);
		super.visit(scopeExp);
	}

	extern (D) private bool usesTemplateInstance(Node)(Node node)
	{
		const enclosingTracking = inference.isTracking;
		scope (success) inference.isTracking = enclosingTracking;
		const enclosingSaw = inference.sawTemplateInstance;
		scope (success) inference.sawTemplateInstance = enclosingSaw;
		inference.isTracking = true;
		inference.sawTemplateInstance = false;

		super.visit(node);
		const found = inference.sawTemplateInstance;

		return found;
	}

	override void visit(AST.StructDeclaration aggregate)
	{
		inference.hasUnnameableReturn = true;
		super.visit(aggregate);
	}

	override void visit(AST.ClassDeclaration aggregate)
	{
		inference.hasUnnameableReturn = true;
		super.visit(aggregate);
	}

	private static struct ReturnInference
	{
		bool returnsValue;
		bool hasUnnameableReturn;
		bool isTracking;
		bool sawTemplateInstance;
		string[] templatedLocals;
	}

	ReturnInference inference;

	private extern (D) static struct ReturnTypeDiagnostic
	{
		ExplicitReturnTypeCheck analyzer;

		void reportAuto(AST.FuncDeclaration func)
		{
			import std.format : format;
			import std.string : lastIndexOf;

			const autoStart = analyzer.source[0 .. func.loc.fileOffset].lastIndexOf("auto");
			analyzer.addErrorMessage([autoStart, autoStart + "auto".length], KEY,
				MESSAGE.format(func.ident.toString()));
		}

		bool isReported(AST.FuncDeclaration func)
		{
			const isAuto = (func.storage_class & STC.auto_) != 0;
			auto functionType = func.type ? func.type.isTypeFunction() : null;
			const isAutoRef = (func.storage_class & (STC.autoref | STC.ref_)) != 0
				|| (functionType !is null && functionType.isRef);

			return isAuto && !isAutoRef && analyzer.templateDepth == 0 && func.fbody !is null
				&& analyzer.inference.returnsValue && !analyzer.inference.hasUnnameableReturn;
		}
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
