module dscanner.analysis.nondeterministic_tests;

import dscanner.analysis.base;
import dscanner.analysis.source_range : findIdentifier;
import std.algorithm.searching : any, canFind;
import std.format : format;

private struct RandomCall
{
	string name;
	size_t argumentsWithGenerator;
}

private static immutable randomCalls = [
	RandomCall("uniform", 3),
	RandomCall("uniform01", 1),
	RandomCall("choice", 2),
	RandomCall("randomShuffle", 2),
	RandomCall("randomSample", 3),
	RandomCall("randomCover", 2),
	RandomCall("randomUUID", 1),
	RandomCall("unpredictableSeed", size_t.max),
	RandomCall("dice", size_t.max),
];

/// Overloads that take a generator are told apart from the default-generator ones by shape.
private bool isUnseededRandomCall(Expression)(string name, Expression[] arguments, bool hasTotalLabel, const string[] numericVariables)
{
	const argumentCount = arguments.length;
	const isNumericVariable = (size_t index) => arguments[index].isIdentifierExp()
		&& numericVariables.canFind(arguments[index].isIdentifierExp().ident.toString());
	const isLiteral = (size_t index) => index < argumentCount
		&& (arguments[index].isIntegerExp() || arguments[index].isRealExp() || arguments[index].isArrayLiteralExp()
			|| isNumericVariable(index));

	if (name == "uniform" && argumentCount == 1)
	{
		return false;
	}

	if (name == "dice")
	{
		return argumentCount < 2 || isLiteral(0);
	}

	if (name == "randomSample" && argumentCount == 3)
	{
		return hasTotalLabel || arguments[2].isIntegerExp() !is null;
	}

	return randomCalls.canFind!(randomCall => randomCall.name == name && argumentCount < randomCall.argumentsWithGenerator);
}

private enum string globalGeneratorName = "rndGen";
private static immutable clockNames = ["currTime", "currStdTime", "currAppTick"];

/**
 * Checks for wall-clock time and unseeded randomness inside unittest blocks.
 *
 * The check is syntactic and only looks at unittests, so it ignores `skipTests` and always visits them.
 * Reported are member accesses named `currTime`, `currStdTime` and `currAppTick`, any reference to
 * `rndGen`, and calls to the `std.random` functions listed in `randomCalls`, whatever they resolve to.
 *
 * A call is exempt when it has enough arguments to pass an explicit generator. A UFCS receiver counts as
 * the first argument unless it is a module path rooted at `std` or at an import alias. Overloads that
 * share an argument count with a generator-free form are told apart by their literal arguments. Only calls
 * are matched, so a variable that merely shares a name with one of the functions is not reported.
 */
extern (C++) class NondeterministicTestsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"nondeterministic_tests_check";

	enum string KEY = "dscanner.suspicious.nondeterministic_tests";
	enum string MESSAGE = "Nondeterministic `%s` in a unittest; inject a fixed value or a seeded generator.";

	extern (D) this(string fileName)
	{
		super(fileName);
	}

	private int unittestDepth;

	override void visit(AST.UnitTestDeclaration unitTest)
	{
		unittestDepth++;
		super.visit(unitTest);
		unittestDepth--;
	}

	override void visit(AST.IdentifierExp identifier)
	{
		const name = identifier.ident.toString().idup;

		if (unittestDepth > 0 && name == globalGeneratorName)
		{
			reportName(identifier.loc.fileOffset, name);
		}

		super.visit(identifier);
	}

	override void visit(AST.DotIdExp access)
	{
		const name = access.ident.toString().idup;

		if (unittestDepth > 0 && (clockNames.canFind(name) || name == globalGeneratorName))
		{
			reportName(access.loc.fileOffset, name);
		}

		super.visit(access);
	}

	override void visit(AST.Module mod)
	{
		auto collector = new ImportAliasCollector!AST(false);
		mod.accept(collector);
		moduleAliases = collector.moduleAliases;
		renamedImports = collector.renamedImports;
		super.visit(mod);
	}

	override void visitVarDecl(AST.VarDeclaration variable)
	{
		auto initializer = variable._init ? variable._init.isExpInitializer() : null;
		const isNumericType = variable.type !is null && variable.type.isTypeBasic() !is null;
		const isNumericLiteral = initializer && (initializer.exp.isIntegerExp() || initializer.exp.isRealExp());

		if (isNumericType || isNumericLiteral)
		{
			numericVariables ~= variable.ident.toString().idup;
		}

		super.visitVarDecl(variable);
	}

	override void visitFuncBody(AST.FuncDeclaration func)
	{
		auto outerNumericVariables = numericVariables;
		auto outerAliases = moduleAliases;
		auto outerRenames = renamedImports;
		auto collector = new ImportAliasCollector!AST(true);
		collector.visitFuncBody(func);
		moduleAliases = outerAliases ~ collector.moduleAliases;
		renamedImports = outerRenames.dup;

		foreach (written, original; collector.renamedImports)
		{
			renamedImports[written] = original;
		}

		super.visitFuncBody(func);
		moduleAliases = outerAliases;
		renamedImports = outerRenames;
		numericVariables = outerNumericVariables;
	}

	override void visit(AST.CallExp call)
	{
		const writtenName = calleeName(call.e1);
		const name = renamedImports.get(writtenName, writtenName);
		auto arguments = callArguments(call);

		if (unittestDepth > 0 && isUnseededRandomCall(name, arguments, hasTotalLabel(call), numericVariables))
		{
			reportName(call.e1.loc.fileOffset, writtenName, name);
		}

		super.visit(call);
	}

	extern (D) private static bool hasTotalLabel(AST.CallExp call)
	{
		return call.names !is null && (*call.names)[].any!(label => label.name !is null && label.name.toString() == "total");
	}

	extern (D) private AST.Expression[] callArguments(AST.CallExp call)
	{
		AST.Expression[] explicitArguments = call.arguments ? (*call.arguments)[] : null;
		auto receiver = receiverOf(call.e1);
		return receiver && !isModulePath(receiver) ? receiver ~ explicitArguments : explicitArguments;
	}

	extern (D) private static string calleeName(AST.Expression callee)
	{
		if (auto identifier = callee.isIdentifierExp())
		{
			return identifier.ident.toString().idup;
		}

		if (auto access = callee.isDotIdExp())
		{
			return access.ident.toString().idup;
		}

		if (auto templated = callee.isDotTemplateInstanceExp())
		{
			return templated.ti.name.toString().idup;
		}

		auto scoped = callee.isScopeExp();
		auto instance = scoped ? scoped.sds.isTemplateInstance() : null;
		return instance ? instance.name.toString().idup : null;
	}

	extern (D) private static AST.Expression receiverOf(AST.Expression callee)
	{
		auto access = callee.isDotIdExp();
		auto templated = callee.isDotTemplateInstanceExp();
		return access ? access.e1 : templated ? templated.e1 : null;
	}

	extern (D) private bool isModulePath(AST.Expression receiver)
	{
		for (; receiver.isDotIdExp() !is null; receiver = receiver.isDotIdExp().e1)
		{
		}

		auto root = receiver.isIdentifierExp();
		return root !is null && (root.ident.toString() == "std" || moduleAliases.canFind(root.ident.toString()));
	}

	private string[] moduleAliases;
	private string[] numericVariables;
	private string[string] renamedImports;

	extern (D) private void reportName(size_t searchStart, string name, string reportedName = null)
	{
		const token = findIdentifier(source, searchStart, name);

		if (reportedName)
		{
			return addErrorMessage([token.start, token.end], KEY, format!MESSAGE(reportedName));
		}

		addErrorMessage([token.start, token.end], KEY, format!MESSAGE(name));
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.nondeterministic_tests_check = Check.enabled;

	assertAnalyzerWarnings(q{
		unittest
		{
			auto now = Clock.currTime(); /+
			                 ^^^^^^^^ [warn]: Nondeterministic `currTime` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto zone = Clock.currTimeZone();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void measure()
		{
			auto now = Clock.currTime();
			auto ticks = MonoTime.currTime;
			auto stamp = Clock.currStdTime;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto expected = SysTime(DateTime(2020, 1, 1));
			auto text = "Clock.currTime and Clock.currStdTime";
			static assert("Clock.currTime".length == 14);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto now = Clock.currTime; /+
			                 ^^^^^^^^ [warn]: Nondeterministic `currTime` in a unittest; inject a fixed value or a seeded generator. +/
			auto ticks = MonoTime.currTime; /+
			                      ^^^^^^^^ [warn]: Nondeterministic `currTime` in a unittest; inject a fixed value or a seeded generator. +/
			auto qualified = std.datetime.Clock.currTime(); /+
			                                    ^^^^^^^^ [warn]: Nondeterministic `currTime` in a unittest; inject a fixed value or a seeded generator. +/
			auto stdTime = Clock.currStdTime(); /+
			                     ^^^^^^^^^^^ [warn]: Nondeterministic `currStdTime` in a unittest; inject a fixed value or a seeded generator. +/
			auto appTick = MonoTime.currAppTick(); /+
			                        ^^^^^^^^^^^ [warn]: Nondeterministic `currAppTick` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Suite
		{
			unittest
			{
				auto check = () => Clock.currTime(); /+
				                         ^^^^^^^^ [warn]: Nondeterministic `currTime` in a unittest; inject a fixed value or a seeded generator. +/
				void helper()
				{
					Clock.currTime(); /+
					      ^^^^^^^^ [warn]: Nondeterministic `currTime` in a unittest; inject a fixed value or a seeded generator. +/
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto roll = uniform(0, 10); /+
			            ^^^^^^^ [warn]: Nondeterministic `uniform` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto roll = uniform!"[]"(0, 10); /+
			            ^^^^^^^ [warn]: Nondeterministic `uniform` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto shuffled = [1, 2].randomShuffle(); /+
			                       ^^^^^^^^^^^^^ [warn]: Nondeterministic `randomShuffle` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto picked = std.random.uniform!"[]"(0, 10); /+
			                         ^^^^^^^ [warn]: Nondeterministic `uniform` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto unit = uniform01(); /+
			            ^^^^^^^^^ [warn]: Nondeterministic `uniform01` in a unittest; inject a fixed value or a seeded generator. +/
			auto id = randomUUID(); /+
			          ^^^^^^^^^^ [warn]: Nondeterministic `randomUUID` in a unittest; inject a fixed value or a seeded generator. +/
			auto seed = unpredictableSeed(); /+
			            ^^^^^^^^^^^^^^^^^ [warn]: Nondeterministic `unpredictableSeed` in a unittest; inject a fixed value or a seeded generator. +/
			auto side = dice(0.5, 0.5); /+
			            ^^^^ [warn]: Nondeterministic `dice` in a unittest; inject a fixed value or a seeded generator. +/
			auto one = choice([1, 2]); /+
			           ^^^^^^ [warn]: Nondeterministic `choice` in a unittest; inject a fixed value or a seeded generator. +/
			auto cover = randomCover([1, 2]); /+
			             ^^^^^^^^^^^ [warn]: Nondeterministic `randomCover` in a unittest; inject a fixed value or a seeded generator. +/
			auto sample = randomSample([1, 2], 1); /+
			              ^^^^^^^^^^^^ [warn]: Nondeterministic `randomSample` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper()
		{
			auto roll = uniform(0, 10);
			auto unit = uniform01();
			auto id = randomUUID();
			auto seed = unpredictableSeed();
			auto side = dice(0.5, 0.5);
			auto shuffled = [1, 2].randomShuffle();
			auto generator = rndGen;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto scale = uniformScale(2);
			auto zone = currTimeZone();
			auto picks = choices([1, 2]);
			auto custom = myRndGen;
			auto shuffler = randomShuffler(1);
			auto name = "uniform(0, 10) and randomUUID() and rndGen";
			static assert("uniform".length == 7);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto generator = Random(42);
			auto twister = Mt19937(1);
			auto fixed = SysTime(DateTime(2020, 1, 1));
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto generator = rndGen; /+
			                 ^^^^^^ [warn]: Nondeterministic `rndGen` in a unittest; inject a fixed value or a seeded generator. +/
			auto qualified = std.random.rndGen; /+
			                            ^^^^^^ [warn]: Nondeterministic `rndGen` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto generator = Random(42);
			auto roll = uniform(0, 10, generator);
			auto inclusive = uniform!"[]"(0, 10, generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto generator = Random(42);
			auto unit = uniform01(generator);
			auto precise = uniform01!double(generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto generator = Random(42);
			auto picked = choice(values, generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto generator = Random(42);
			randomShuffle(values, generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto generator = Random(42);
			auto cover = randomCover(values, generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto generator = Random(42);
			auto sample = randomSample(values, 2, generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto generator = Random(42);
			auto id = randomUUID(generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto generator = Random(42);
			values.randomShuffle(generator);
			auto picked = values.choice(generator);
			auto sample = values.randomSample(2, generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto first = uniform(0, 10); /+
			             ^^^^^^^ [warn]: Nondeterministic `uniform` in a unittest; inject a fixed value or a seeded generator. +/
			auto second = uniform(0, 10); /+
			              ^^^^^^^ [warn]: Nondeterministic `uniform` in a unittest; inject a fixed value or a seeded generator. +/
			auto roll = std.random.uniform(0, 10); /+
			                       ^^^^^^^ [warn]: Nondeterministic `uniform` in a unittest; inject a fixed value or a seeded generator. +/
			auto seeded = std.random.uniform(0, 10, Random(42));
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto side = dice(generator, 0.5, 0.5);
			auto weighted = dice(0.5, 0.25, 0.25); /+
			                ^^^^ [warn]: Nondeterministic `dice` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			struct Local
			{
				unittest
				{
					auto now = Clock.currTime(); /+
					                 ^^^^^^^^ [warn]: Nondeterministic `currTime` in a unittest; inject a fixed value or a seeded generator. +/
				}
			}
			auto later = Clock.currTime(); /+
			                   ^^^^^^^^ [warn]: Nondeterministic `currTime` in a unittest; inject a fixed value or a seeded generator. +/
		}

		void helper()
		{
			auto now = Clock.currTime();
		}
	}c, sac);

	StaticAnalysisConfig skippingTests = disabledConfig();
	skippingTests.nondeterministic_tests_check = Check.skipTests;

	assertAnalyzerWarnings(q{
		unittest
		{
			auto now = Clock.currTime(); /+
			                 ^^^^^^^^ [warn]: Nondeterministic `currTime` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, skippingTests);

	assertAnalyzerWarnings(q{
		import std.random;
		unittest
		{
			auto rng = Random(42);
			auto n = uniform!int(rng);
			auto v = dice(rng, 1, 2);
			auto w = rng.dice(1, 2);
			auto bits = rng.uniform!ubyte();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import r = std.random;
		unittest
		{
			auto n = r.uniform(0, 10); /+
			           ^^^^^^^ [warn]: Nondeterministic `uniform` in a unittest; inject a fixed value or a seeded generator. +/
			auto seeded = r.uniform(0, 10, generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import std.random : pick = uniform;
		unittest
		{
			auto n = pick(0, 10); /+
			         ^^^^ [warn]: Nondeterministic `uniform` in a unittest; inject a fixed value or a seeded generator. +/
			auto seeded = pick(0, 10, generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import std.random;
		unittest
		{
			auto s = randomSample([1, 2, 3], 1, 3); /+
			         ^^^^^^^^^^^^ [warn]: Nondeterministic `randomSample` in a unittest; inject a fixed value or a seeded generator. +/
			auto seeded = randomSample([1, 2, 3], 1, generator);
			auto both = randomSample([1, 2, 3], 1, 3, generator);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto n = r.uniform(0, 10); /+
			           ^^^^^^^ [warn]: Nondeterministic `uniform` in a unittest; inject a fixed value or a seeded generator. +/
		}
		import r = std.random;
	}c, sac);

	assertAnalyzerWarnings(q{
		void load() { import std.random : draw = uniform; }
		int draw(int a, int b) { return a; }
		unittest { assert(draw(0, 1) == 0); }
	}c, sac);

	assertAnalyzerWarnings(q{
		import std.random;
		unittest
		{
			int[] a = [1, 2, 3];
			auto s = randomSample(a, 1, total: a.length); /+
			         ^^^^^^^^^^^^ [warn]: Nondeterministic `randomSample` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		import std.random;
		unittest
		{
			double a = 0.25, b = 0.75;
			auto n = dice(a, b); /+
			         ^^^^ [warn]: Nondeterministic `dice` in a unittest; inject a fixed value or a seeded generator. +/
		}
	}c, sac);
}
