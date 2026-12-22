module dscanner.analysis.flag_params;

import dscanner.analysis.base;
import dmd.astenums : STC, TY;
import dmd.visitor;
import dmd.visitor.transitive;
import std.algorithm.searching : endsWith;
import std.format : format;

/// Checks for bool parameters and bare true or false call arguments
extern (C++) class FlagParamsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"flag_params_check";

	enum string KEY = "dscanner.style.flag_params";
	enum string ARGUMENT_MESSAGE = "Bare `%s` argument; use a named enum or a named argument.";
	enum string PARAMETER_MESSAGE = "Parameter `%s` is a bool flag; split the function or use a named enum.";

	private string[] ignoredCalls;

	extern (D) this(string fileName, bool skipTests = false, string ignoredCalls = "")
	{
		import std.algorithm : filter, map, splitter;
		import std.array : array;
		import std.string : strip;

		super(fileName, skipTests);
		this.ignoredCalls = ignoredCalls.splitter(',').map!strip.filter!(name => name.length > 0).array;
	}

	private size_t propertySectionDepth;

	override void visit(AST.FuncDeclaration func)
	{
		checkParameters(func);
		const enclosingSectionDepth = propertySectionDepth;
		propertySectionDepth = 0;
		super.visit(func);
		propertySectionDepth = enclosingSectionDepth;
	}

	override void visit(AST.TemplateDeclaration templ)
	{
		const isEponymousFunction = templ.members !is null && templ.members.length == 1;
		auto func = isEponymousFunction ? (*templ.members)[0].isFuncDeclaration() : null;

		if (func !is null && func.ident == templ.ident)
		{
			checkParameters(func);
		}

		super.visit(templ);
	}

	override void visit(AST.StorageClassDeclaration section)
	{
		const isPropertySection = (section.stc & STC.property) != 0;
		propertySectionDepth += isPropertySection;
		super.visit(section);
		propertySectionDepth -= isPropertySection;
	}

	override void visit(AST.NewAnonClassExp newExp)
	{
		foreach (argument; newExp.arguments ? (*newExp.arguments)[] : null)
		{
			if (!isLabelledInSource(argument.loc.fileOffset))
			{
				checkArgument(argument);
		}
			}

		super.visit(newExp);
	}

	extern (D) private void checkParameters(AST.FuncDeclaration func)
	{
		auto parameters = func.type.isTypeFunction().parameterList.parameters;

		if (parameters is null || isExempt(func))
		{
			return;
		}

		foreach (parameter; (*parameters)[])
		{
			checkParameter(parameter);
		}
	}

	override void visit(AST.CtorDeclaration ctor)
	{
		visit(cast(AST.FuncDeclaration) ctor);
	}

	override void visit(AST.CallExp call)
	{
		if (!isIgnoredCall(call))
		{
			checkArguments(call.arguments, call.names);
		}

		super.visit(call);
	}

	/// True when the callee is listed in `flag_params_ignored_calls`, matched by its last name
	extern (D) private bool isIgnoredCall(AST.CallExp call)
	{
		import std.algorithm.searching : canFind;

		auto member = call.e1.isDotIdExp();
		auto identifier = call.e1.isIdentifierExp();
		auto name = member !is null ? member.ident : identifier !is null ? identifier.ident : null;
		return name !is null && ignoredCalls.canFind(name.toString());
	}

	override void visit(AST.NewExp newExp)
	{
		checkArguments(newExp.arguments, newExp.names);
		super.visit(newExp);
	}

	extern (D) private void checkArguments(AST.Expressions* arguments, AST.ArgumentLabels* names)
	{
		foreach (index, argument; arguments ? (*arguments)[] : null)
		{
			if (!isNamed(names, index))
			{
				checkArgument(argument);
		}
			}
	}

	extern (D) private static bool isNamed(AST.ArgumentLabels* names, size_t argumentIndex)
	{
		return names !is null && argumentIndex < names.length && (*names)[argumentIndex].name !is null;
	}

	extern (D) private bool isLabelledInSource(size_t argumentOffset)
	{
		import std.string : stripRight;

		return source[0 .. argumentOffset].stripRight.endsWith(':');
	}

	extern (D) private void checkArgument(AST.Expression argument)
	{
		auto boolLiteral = argument.isIntegerExp();

		if (boolLiteral is null || boolLiteral.type is null || boolLiteral.type.ty != TY.Tbool)
		{
			return;
		}

		const literal = boolLiteral.getInteger() ? "true" : "false";
		addErrorMessage(
			[argument.loc.fileOffset, argument.loc.fileOffset + literal.length],
			KEY, format!ARGUMENT_MESSAGE(literal));
	}

	extern (D) private void checkParameter(AST.Parameter parameter)
	{
		if (parameter.ident is null || parameter.type.ty != TY.Tbool)
		{
			return;
		}

		const name = cast(string) parameter.ident.toString();
		addErrorMessage(
			[parameter.loc.fileOffset, parameter.loc.fileOffset + name.length],
			KEY, format!PARAMETER_MESSAGE(name));
	}

	extern (D) private bool isExempt(AST.FuncDeclaration func)
	{
		import std.ascii : isUpper;

		const name = cast(string) func.ident.toString();
		const isOperatorOverload = name.length > 2 && name[0 .. 2] == "op" && name[2].isUpper;
		import std.algorithm.searching : canFind;

		return func.type.isTypeFunction().isProperty || propertySectionDepth > 0 || isOperatorOverload
			|| ignoredCalls.canFind(name);
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.flag_params_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			isValid.should.equal(true); /+
			                     ^^^^ [warn]: Bare `true` argument; use a named enum or a named argument. +/
		}
	}c, sac);

	StaticAnalysisConfig ignoring = sac;
	ignoring.flag_params_ignored_calls = "equal, Json";

	assertAnalyzerWarnings(q{
		void test()
		{
			isValid.should.equal(true);
			auto value = Json(false);
			run(true); /+
			    ^^^^ [warn]: Bare `true` argument; use a named enum or a named argument. +/
		}

		struct Query
		{
			Query equal(bool value) { return this; }
		}
	}c, ignoring);

	assertAnalyzerWarnings(q{
		void run(bool verbose) {} /+
		              ^^^^^^^ [warn]: Parameter `verbose` is a bool flag; split the function or use a named enum. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Widget
		{
			@property void enabled(bool value) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Flag
		{
			void opAssign(bool value) {}
			bool opEquals(bool other) { return true; }
			T opCast(T)(bool strict) { return T.init; }
			void opCustomThing(bool value) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto lambda = (bool flag) => flag;
			auto literal = function(bool flag) { return flag; };
			auto closure = delegate(bool flag) { return flag; };
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			run(true); /+
			    ^^^^ [warn]: Bare `true` argument; use a named enum or a named argument. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			run(verbose: true);
			run(verbose: false);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto foo = new Foo(true); /+
			                   ^^^^ [warn]: Bare `true` argument; use a named enum or a named argument. +/
			auto bar = new Foo(verbose: false);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		bool isReady(int count) { return true; }
		void test()
		{
			bool local = true;
			local = false;
			assert(true);
			foo!true;
			bar!(false)(1);
		}
		bool pick() { return false; }
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			run(a && true);
			run(!false);
			run(cond ? true : false);
			run(cast(bool) 1);
			run(1);
			run(flag);
			run(isReady());
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void arrays(bool[] flags, bool* pointer, Nullable!bool maybe, bool[3] fixed, bool[string] lookup) {}
		void callbacks(void delegate(bool) onDone, bool function(bool) check) {}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Service
		{
			void start(bool force) /+
			                ^^^^^ [warn]: Parameter `force` is a bool flag; split the function or use a named enum. +/
			{
			}
		}
		struct Point
		{
			this(bool visible) {} /+
			          ^^^^^^^ [warn]: Parameter `visible` is a bool flag; split the function or use a named enum. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void both(
			bool first, /+
			     ^^^^^ [warn]: Parameter `first` is a bool flag; split the function or use a named enum. +/
			int middle,
			bool second /+
			     ^^^^^^ [warn]: Parameter `second` is a bool flag; split the function or use a named enum. +/
		)
		{
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void qualified(
			in bool flag, /+
			        ^^^^ [warn]: Parameter `flag` is a bool flag; split the function or use a named enum. +/
			const bool other, /+
			           ^^^^^ [warn]: Parameter `other` is a bool flag; split the function or use a named enum. +/
			scope bool third = false /+
			           ^^^^^ [warn]: Parameter `third` is a bool flag; split the function or use a named enum. +/
		)
		{
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		interface Runner
		{
			void run(bool fast); /+
			              ^^^^ [warn]: Parameter `fast` is a bool flag; split the function or use a named enum. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			run(false); /+
			    ^^^^^ [warn]: Bare `false` argument; use a named enum or a named argument. +/
			obj.run(false); /+
			        ^^^^^ [warn]: Bare `false` argument; use a named enum or a named argument. +/
			enforce(true); /+
			        ^^^^ [warn]: Bare `true` argument; use a named enum or a named argument. +/
			run(1, true, 2); /+
			       ^^^^ [warn]: Bare `true` argument; use a named enum or a named argument. +/
			outer(inner(true)); /+
			            ^^^^ [warn]: Bare `true` argument; use a named enum or a named argument. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void ignored(bool, int) {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void open(bool readOnly) {} /+
		               ^^^^^^^^ [warn]: Parameter `readOnly` is a bool flag; split the function or use a named enum. +/
		void operate(bool fast) {} /+
		                  ^^^^ [warn]: Parameter `fast` is a bool flag; split the function or use a named enum. +/
		void options(bool verbose) {} /+
		                  ^^^^^^^ [warn]: Parameter `verbose` is a bool flag; split the function or use a named enum. +/
		void op(bool negate) {} /+
		             ^^^^^^ [warn]: Parameter `negate` is a bool flag; split the function or use a named enum. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		void configure(T)(T value, bool verbose) {} /+
		                                ^^^^^^^ [warn]: Parameter `verbose` is a bool flag; split the function or use a named enum. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Flag
		{
			T opCast(T)(bool strict) { return T.init; }
			@property void enabled(T)(bool value) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Widget
		{
			@property:
			void enabled(bool value) {}
			bool visible() { return true; }
		}
		struct Panel
		{
			@property
			{
				void shown(bool value) {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto instance = new class(true) /+
			                          ^^^^ [warn]: Bare `true` argument; use a named enum or a named argument. +/
			{
				this(bool enabled) {} /+
				          ^^^^^^^ [warn]: Parameter `enabled` is a bool flag; split the function or use a named enum. +/
			};
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto instance = new class(enabled: true)
			{
				this(bool enabled) {} /+
				          ^^^^^^^ [warn]: Parameter `enabled` is a bool flag; split the function or use a named enum. +/
			};
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Widget
		{
			@property:
			bool value()
			{
				void nested(bool flag) {} /+
				                 ^^^^ [warn]: Parameter `flag` is a bool flag; split the function or use a named enum. +/
				return false;
			}
		}
	}c, sac);
}
