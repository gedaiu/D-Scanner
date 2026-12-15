module dscanner.analysis.callee_below_caller;

import dscanner.analysis.base;
import dmd.visitor;
import dmd.identifier : Identifier;
import dmd.root.array : peekSlice;
import dmd.visitor.transitive;
import std.algorithm.iteration : filter, map;
import std.array : array;
import std.algorithm.searching : any, canFind, countUntil;
import std.format : format;

private string identifierText(Identifier identifier)
{
	return identifier.toString().idup;
}

struct ModuleFunction
{
	string name;
	size_t[2] nameOffsets;
	string[] calledNames;
}

struct MisplacedCallee
{
	string name;
	size_t[2] nameOffsets;
	string firstCaller;
}

MisplacedCallee[] misplacedCallees(const ModuleFunction[] functions)
{
	MisplacedCallee[] misplaced;
	foreach (calleeIndex, callee; functions)
	{
		const isFirstOverload = functions.countUntil!(function_ => function_.name == callee.name) == calleeIndex;
		if (!isFirstOverload)
			continue;

		const callerIndex = firstCallerIndex(functions, callee.name);
		const isCalledFromBelow = callerIndex > cast(ptrdiff_t) calleeIndex;
		if (!isCalledFromBelow)
			continue;

		const caller = functions[callerIndex];
		if (!isMutuallyRecursive(functions, callee.name, caller.name))
			misplaced ~= MisplacedCallee(callee.name, callee.nameOffsets, caller.name);
	}
	return misplaced;
}

ptrdiff_t firstCallerIndex(const ModuleFunction[] functions, string calleeName)
{
	return functions.countUntil!(function_ => function_.name != calleeName && function_.calledNames.canFind(calleeName));
}

bool isMutuallyRecursive(const ModuleFunction[] functions, string calleeName, string callerName)
{
	return functions.any!(function_ => function_.name == calleeName && function_.calledNames.canFind(callerName));
}

/**
 * Checks for module-level functions declared above the function that first calls them.
 *
 * The check is syntactic: `value.name` and `value.name!T` count as calls of a module-level
 * function `name`, whatever the type of `value` is.
 */
extern (C++) class CalleeBelowCallerCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"callee_below_caller_check";

	enum string KEY = "dscanner.style.callee_below_caller";

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.Module mod)
	{
		auto collector = new ModuleFunctionCollector!AST;
		mod.accept(collector);
		foreach (misplaced; misplacedCallees(collector.functions))
			addErrorMessage(misplaced.nameOffsets, KEY,
				format!"Function `%s` is declared above its first caller `%s`; move it below."(
					misplaced.name, misplaced.firstCaller));
	}
}

extern (C++) private class ModuleFunctionCollector(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	ModuleFunction[] functions;

	override void visit(AST.StructDeclaration) {}

	override void visit(AST.ClassDeclaration) {}

	override void visit(AST.UnionDeclaration) {}

	override void visit(AST.InterfaceDeclaration) {}

	override void visit(AST.UnitTestDeclaration) {}

	override void visit(AST.TemplateDeclaration declaration)
	{
		const isEponymousFunction = declaration.members.length == 1
			&& (*declaration.members)[0].isFuncDeclaration() !is null
			&& (*declaration.members)[0].ident == declaration.ident;
		if (isEponymousFunction)
			(*declaration.members)[0].accept(this);
	}

	override void visit(AST.FuncDeclaration func)
	{
		auto callCollector = new CalledNameCollector!AST;
		func.accept(callCollector);
		const name = identifierText(func.ident);
		const start = func.loc.fileOffset;
		functions ~= ModuleFunction(name, [start, start + name.length], callCollector.calledNames);
	}
}

extern (C++) private class CalledNameCollector(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	string[] calledNames;
	private string[] localNames;

	override void visit(AST.FuncDeclaration func)
	{
		localNames ~= identifierText(func.ident);
		const scopeStart = localNames.length;
		auto parameters = func.type.isTypeFunction().parameterList.parameters.peekSlice();
		localNames ~= parameters.filter!(parameter => parameter.ident !is null)
			.map!(parameter => identifierText(parameter.ident))
			.array;
		super.visit(func);
		localNames.length = scopeStart;
	}

	override void visit(AST.CompoundStatement statement)
	{
		const scopeStart = localNames.length;
		super.visit(statement);
		localNames.length = scopeStart;
	}

	override void visit(AST.ForStatement statement)
	{
		const scopeStart = localNames.length;
		super.visit(statement);
		localNames.length = scopeStart;
	}

	override void visit(AST.ForeachStatement statement)
	{
		const scopeStart = localNames.length;
		localNames ~= (*statement.parameters)[]
			.filter!(parameter => parameter.ident !is null)
			.map!(parameter => identifierText(parameter.ident))
			.array;
		super.visit(statement);
		localNames.length = scopeStart;
	}

	override void visit(AST.VarDeclaration variable)
	{
		localNames ~= identifierText(variable.ident);
		super.visit(variable);
	}

	override void visit(AST.AliasDeclaration alias_)
	{
		localNames ~= identifierText(alias_.ident);
		super.visit(alias_);
	}

	override void visit(AST.CallExp call)
	{
		const name = calleeName(call.e1);
		if (name !is null && !localNames.canFind(name))
			calledNames ~= name;
		super.visit(call);
	}

	extern (D) private static string calleeName(AST.Expression callee)
	{
		if (auto identifier = callee.isIdentifierExp())
			return identifierText(identifier.ident);
		auto scoped = callee.isScopeExp();
		auto instance = scoped ? scoped.sds.isTemplateInstance() : null;
		return instance ? identifierText(instance.name) : null;
	}

	override void visit(AST.DotTemplateInstanceExp access)
	{
		calledNames ~= identifierText(access.ti.name);
		super.visit(access);
	}

	override void visit(AST.DotIdExp access)
	{
		calledNames ~= identifierText(access.ident);
		super.visit(access);
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.callee_below_caller_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void helper() {} /+
		     ^^^^^^ [warn]: Function `helper` is declared above its first caller `main`; move it below. +/

		void main()
		{
			helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void main()
		{
			helper();
		}

		void helper() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		unittest
		{
			helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		static this()
		{
			helper();
		}

		shared static ~this()
		{
			helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		struct Runner
		{
			void run()
			{
				helper();
			}
		}

		class Worker
		{
			void work()
			{
				helper();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		void unrelated() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void walk(int depth)
		{
			walk(depth - 1);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void caller()
		{
			helper();
		}

		void helper() {}

		void laterCaller()
		{
			helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		void main(int helper)
		{
			int other = helper;
		}

		void second()
		{
			int helper = 1;
			helper += 2;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void main()
		{
			auto action = () { helper(); };
		}

		void helper() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		union Bits
		{
			void run() { helper(); }
		}

	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		interface Source
		{
			final void run() { helper(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		struct Box(T)
		{
			void run() { helper(); }
		}

		class Holder(T)
		{
			void run() { helper(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper(int value) {} /+
		     ^^^^^^ [warn]: Function `helper` is declared above its first caller `main`; move it below. +/

		void main()
		{
			int number;
			number.helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper(int value) {} /+
		     ^^^^^^ [warn]: Function `helper` is declared above its first caller `main`; move it below. +/

		void main()
		{
			int number;
			auto reference = number.helper;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper(T)(T value) {} /+
		     ^^^^^^ [warn]: Function `helper` is declared above its first caller `main`; move it below. +/

		void main()
		{
			helper(1);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper(T)(T value) {} /+
		     ^^^^^^ [warn]: Function `helper` is declared above its first caller `main`; move it below. +/

		void main()
		{
			helper!int(1);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper(T)(int value) {} /+
		     ^^^^^^ [warn]: Function `helper` is declared above its first caller `main`; move it below. +/

		void main()
		{
			int number;
			number.helper!int();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void ping(int depth)
		{
			pong(depth - 1);
		}

		void pong(int depth)
		{
			ping(depth - 1);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper(int value) {} /+
		     ^^^^^^ [warn]: Function `helper` is declared above its first caller `main`; move it below. +/

		void helper(string value) {}

		void main()
		{
			helper(1);
			helper("text");
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper(int value) {} /+
		     ^^^^^^ [warn]: Function `helper` is declared above its first caller `main`; move it below. +/

		void helper(string value)
		{
			helper(1);
		}

		void main()
		{
			helper("text");
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void ping(int depth) {}

		void ping(string label)
		{
			pong();
		}

		void pong()
		{
			ping(1);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		void main()
		{
			void helper() {}
			helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		void main()
		{
			auto helper = () {};
			helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		void main(void function() helper)
		{
			helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void first() {} /+
		     ^^^^^ [warn]: Function `first` is declared above its first caller `main`; move it below. +/

		void second() {} /+
		     ^^^^^^ [warn]: Function `second` is declared above its first caller `main`; move it below. +/

		void main()
		{
			first();
			second();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void inNested() {} /+
		     ^^^^^^^^ [warn]: Function `inNested` is declared above its first caller `main`; move it below. +/

		void inLambda() {} /+
		     ^^^^^^^^ [warn]: Function `inLambda` is declared above its first caller `main`; move it below. +/

		void main()
		{
			void nested()
			{
				inNested();
			}
			auto lambda = () { inLambda(); };
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		version (all)
		{
			void inVersion() {} /+
			     ^^^^^^^^^ [warn]: Function `inVersion` is declared above its first caller `main`; move it below. +/
		}

		static if (true)
		{
			void inStaticIf() {} /+
			     ^^^^^^^^^^ [warn]: Function `inStaticIf` is declared above its first caller `main`; move it below. +/
		}

		public
		{
			void inAttributeBlock() {} /+
			     ^^^^^^^^^^^^^^^^ [warn]: Function `inAttributeBlock` is declared above its first caller `main`; move it below. +/
		}

		void main()
		{
			inVersion();
			inStaticIf();
			inAttributeBlock();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Worker
		{
			void helper() {}
		}

		void main()
		{
			helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		auto global = () { helper(); };
		int counter = compute();

		int compute()
		{
			return 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {} /+
		     ^^^^^^ [warn]: Function `helper` is declared above its first caller `use`; move it below. +/

		void use()
		{
			{
				auto helper = () {};
			}
			helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		void use()
		{
			auto helper = () {};
			helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		template Group(T)
		{
			void helper() {}
		}

		void use()
		{
			Group!int.helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}

		unittest
		{
			void check()
			{
				helper();
			}
			check();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}
		void use(void function()[] callbacks)
		{
			foreach (helper; callbacks)
				helper();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void helper() {}
		void other() {}
		void use()
		{
			alias helper = other;
			helper();
		}
	}c, sac);
}
