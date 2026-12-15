module dscanner.analysis.nondeterministic_tests;

import dscanner.analysis.base;
import dscanner.analysis.source_range : findIdentifier;
import std.algorithm.searching : canFind;
import std.format : format;

private enum size_t neverSeeded = size_t.max;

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
	RandomCall("unpredictableSeed", neverSeeded),
	RandomCall("dice", neverSeeded),
];

private bool isUnseededRandomCall(string name, size_t argumentCount)
{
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
 * the first argument unless it is a module path rooted at `std`. `dice` is always reported, and only
 * calls are matched, so a variable that merely shares a name with one of the functions is not reported.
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
			reportName(identifier.loc.fileOffset, name);
		super.visit(identifier);
	}

	override void visit(AST.DotIdExp access)
	{
		const name = access.ident.toString().idup;
		if (unittestDepth > 0 && (clockNames.canFind(name) || name == globalGeneratorName))
			reportName(access.loc.fileOffset, name);
		super.visit(access);
	}

	override void visit(AST.CallExp call)
	{
		const name = calleeName(call.e1);
		const argumentCount = (call.arguments ? call.arguments.length : 0) + receiverArgumentCount(call.e1);
		if (unittestDepth > 0 && isUnseededRandomCall(name, argumentCount))
			reportName(call.e1.loc.fileOffset, name);
		super.visit(call);
	}

	extern (D) private static string calleeName(AST.Expression callee)
	{
		if (auto identifier = callee.isIdentifierExp())
			return identifier.ident.toString().idup;
		if (auto access = callee.isDotIdExp())
			return access.ident.toString().idup;
		if (auto templated = callee.isDotTemplateInstanceExp())
			return templated.ti.name.toString().idup;
		auto scoped = callee.isScopeExp();
		auto instance = scoped ? scoped.sds.isTemplateInstance() : null;
		return instance ? instance.name.toString().idup : null;
	}

	extern (D) private static size_t receiverArgumentCount(AST.Expression callee)
	{
		auto access = callee.isDotIdExp();
		auto templated = callee.isDotTemplateInstanceExp();
		auto receiver = access ? access.e1 : templated ? templated.e1 : null;
		return receiver && !isStdModulePath(receiver) ? 1 : 0;
	}

	extern (D) private static bool isStdModulePath(AST.Expression receiver)
	{
		for (; receiver.isDotIdExp() !is null; receiver = receiver.isDotIdExp().e1)
		{
		}
		auto root = receiver.isIdentifierExp();
		return root !is null && root.ident.toString() == "std";
	}

	extern (D) private void reportName(size_t searchStart, string name)
	{
		const token = findIdentifier(source, searchStart, name);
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
			auto side = dice(generator, 0.5, 0.5); /+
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
}
