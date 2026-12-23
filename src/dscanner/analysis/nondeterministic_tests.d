module dscanner.analysis.nondeterministic_tests;

import dscanner.analysis.base;
import dscanner.analysis.source_range : findIdentifier;
import std.algorithm.searching : canFind;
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
private bool isUnseededRandomCall(Call, Expression)(string name, Call call,
	Expression[] arguments, const string[] numericVariables)
{
	bool hasTotalLabel()
	{
		foreach (label; call.names ? (*call.names)[] : null)
		{
			if (label.name !is null && label.name.toString() == "total")
			{
				return true;
			}
		}

		return false;
	}

	const argumentCount = arguments.length;

	if (name == "uniform" && argumentCount == 1)
	{
		return false;
	}

	const isNumericVariable = (size_t index) => arguments[index].isIdentifierExp()
		&& numericVariables.canFind(arguments[index].isIdentifierExp().ident.toString());
	const isLiteral = (size_t index) => index < argumentCount
		&& (arguments[index].isIntegerExp() || arguments[index].isRealExp() || arguments[index].isArrayLiteralExp()
			|| isNumericVariable(index));

	if (name == "dice")
	{
		return argumentCount < 2 || isLiteral(0);
	}

	if (name == "randomSample" && argumentCount == 3)
	{
		return hasTotalLabel() || arguments[2].isIntegerExp() !is null;
	}

	foreach (randomCall; randomCalls)
	{
		if (randomCall.name == name && argumentCount < randomCall.argumentsWithGenerator)
		{
			return true;
		}
	}

	return false;
}

private enum string globalGeneratorName = "rndGen";
private static immutable clockNames = ["currTime", "currStdTime", "currAppTick"];

/// Flags wall-clock reads and unseeded randomness in unittests, including when `skipTests` is enabled.
extern (C++) final class NondeterministicTestsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"nondeterministic_tests_check";

	enum string KEY = "dscanner.suspicious.nondeterministic_tests";
	enum string MESSAGE = "Nondeterministic `%s` in a unittest; inject a fixed value or a seeded generator.";

	extern (D) this(string fileName)
	{
		super(fileName);
	}

	int unittestDepth;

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
		imports.collect(mod);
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
		scope (success) numericVariables = outerNumericVariables;
		auto outerImports = imports;
		imports = imports.withFunction(func);
		super.visitFuncBody(func);
		imports = outerImports;
	}

	override void visit(AST.CallExp call)
	{
		const writtenName = calleeName(call.e1);
		const name = imports.renames.get(writtenName, writtenName);
		auto arguments = CallArguments(this).callArguments(call);

		if (unittestDepth > 0 && isUnseededRandomCall(name, call, arguments, numericVariables))
		{
			auto calleeExpression = call.e1;
			reportName(calleeExpression.loc.fileOffset, writtenName, name);
		}

		super.visit(call);
	}

	ImportAliases!AST imports;
	string[] numericVariables;

	extern (D) private void reportName(size_t searchStart, string name, string reportedName = null)
	{
		const token = findIdentifier(source, searchStart, name);

		if (reportedName)
		{
			return addErrorMessage([token.start, token.end], KEY, format!MESSAGE(reportedName));
		}

		addErrorMessage([token.start, token.end], KEY, format!MESSAGE(name));
	}

	private extern (D) static struct CallArguments
	{
		NondeterministicTestsCheck analyzer;

		AST.Expression[] callArguments(AST.CallExp call)
		{
			AST.Expression[] explicitArguments = call.arguments ? (*call.arguments)[] : null;
			auto receiver = receiverOf(call.e1);
			return receiver && !isModulePath(receiver) ? receiver ~ explicitArguments : explicitArguments;
		}

		static AST.Expression receiverOf(AST.Expression callee)
		{
			auto access = callee.isDotIdExp();
			auto templated = callee.isDotTemplateInstanceExp();
			return access ? access.e1 : templated ? templated.e1 : null;
		}

		bool isModulePath(AST.Expression receiver)
		{
			auto rootExpression = receiver;

			while (auto access = rootExpression.isDotIdExp())
			{
				rootExpression = access.e1;
			}

			auto root = rootExpression.isIdentifierExp();

			return root !is null && (root.ident.toString() == "std"
				|| analyzer.imports.modules.canFind(root.ident.toString()));
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import dmd.astcodegen : ASTCodegen;

	enum clockMessage = NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("currTime");

	StaticAnalysisConfig sac = disabledConfig();
	sac.nondeterministic_tests_check = Check.enabled;

	assertAnalyzerWarnings(q{
		unittest
		{
			auto now = Clock.currTime(); /+
			                 ^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		clockMessage,
	), sac);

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
			                 ^^^^^^^^ [warn]: %s +/
			auto ticks = MonoTime.currTime; /+
			                      ^^^^^^^^ [warn]: %s +/
			auto qualified = std.datetime.Clock.currTime(); /+
			                                    ^^^^^^^^ [warn]: %s +/
			auto stdTime = Clock.currStdTime(); /+
			                     ^^^^^^^^^^^ [warn]: %s +/
			auto appTick = MonoTime.currAppTick(); /+
			                        ^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		clockMessage,
		clockMessage,
		clockMessage,
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("currStdTime"),
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("currAppTick"),
	), sac);

	assertAnalyzerWarnings(q{
		struct Suite
		{
			unittest
			{
				auto check = () => Clock.currTime(); /+
				                         ^^^^^^^^ [warn]: %s +/
				void helper()
				{
					Clock.currTime(); /+
					      ^^^^^^^^ [warn]: %s +/
				}
			}
		}
	}c.format(
		clockMessage,
		clockMessage,
	), sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto roll = uniform(0, 10); /+
			            ^^^^^^^ [warn]: %s +/
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("uniform"),
	), sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto roll = uniform!"[]"(0, 10); /+
			            ^^^^^^^ [warn]: %s +/
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("uniform"),
	), sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto shuffled = [1, 2].randomShuffle(); /+
			                       ^^^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("randomShuffle"),
	), sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto picked = std.random.uniform!"[]"(0, 10); /+
			                         ^^^^^^^ [warn]: %s +/
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("uniform"),
	), sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto unit = uniform01(); /+
			            ^^^^^^^^^ [warn]: %s +/
			auto id = randomUUID(); /+
			          ^^^^^^^^^^ [warn]: %s +/
			auto seed = unpredictableSeed(); /+
			            ^^^^^^^^^^^^^^^^^ [warn]: %s +/
			auto side = dice(0.5, 0.5); /+
			            ^^^^ [warn]: %s +/
			auto one = choice([1, 2]); /+
			           ^^^^^^ [warn]: %s +/
			auto cover = randomCover([1, 2]); /+
			             ^^^^^^^^^^^ [warn]: %s +/
			auto sample = randomSample([1, 2], 1); /+
			              ^^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("uniform01"),
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("randomUUID"),
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("unpredictableSeed"),
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("dice"),
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("choice"),
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("randomCover"),
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("randomSample"),
	), sac);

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
			                 ^^^^^^ [warn]: %s +/
			auto qualified = std.random.rndGen; /+
			                            ^^^^^^ [warn]: %s +/
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("rndGen"),
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("rndGen"),
	), sac);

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
			             ^^^^^^^ [warn]: %s +/
			auto second = uniform(0, 10); /+
			              ^^^^^^^ [warn]: %s +/
			auto roll = std.random.uniform(0, 10); /+
			                       ^^^^^^^ [warn]: %s +/
			auto seeded = std.random.uniform(0, 10, Random(42));
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("uniform"),
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("uniform"),
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("uniform"),
	), sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto side = dice(generator, 0.5, 0.5);
			auto weighted = dice(0.5, 0.25, 0.25); /+
			                ^^^^ [warn]: %s +/
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("dice"),
	), sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			struct Local
			{
				unittest
				{
					auto now = Clock.currTime(); /+
					                 ^^^^^^^^ [warn]: %s +/
				}
			}
			auto later = Clock.currTime(); /+
			                   ^^^^^^^^ [warn]: %s +/
		}

		void helper()
		{
			auto now = Clock.currTime();
		}
	}c.format(
		clockMessage,
		clockMessage,
	), sac);

	StaticAnalysisConfig skippingTests = disabledConfig();
	skippingTests.nondeterministic_tests_check = Check.skipTests;

	assertAnalyzerWarnings(q{
		unittest
		{
			auto now = Clock.currTime(); /+
			                 ^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		clockMessage,
	), skippingTests);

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
			           ^^^^^^^ [warn]: %s +/
			auto seeded = r.uniform(0, 10, generator);
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("uniform"),
	), sac);

	assertAnalyzerWarnings(q{
		import std.random : pick = uniform;
		unittest
		{
			auto n = pick(0, 10); /+
			         ^^^^ [warn]: %s +/
			auto seeded = pick(0, 10, generator);
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("uniform"),
	), sac);

	assertAnalyzerWarnings(q{
		import std.random;
		unittest
		{
			auto s = randomSample([1, 2, 3], 1, 3); /+
			         ^^^^^^^^^^^^ [warn]: %s +/
			auto seeded = randomSample([1, 2, 3], 1, generator);
			auto both = randomSample([1, 2, 3], 1, 3, generator);
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("randomSample"),
	), sac);

	assertAnalyzerWarnings(q{
		unittest
		{
			auto n = r.uniform(0, 10); /+
			           ^^^^^^^ [warn]: %s +/
		}
		import r = std.random;
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("uniform"),
	), sac);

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
			         ^^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		NondeterministicTestsCheck!ASTCodegen.MESSAGE.format("randomSample"),
	), sac);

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
