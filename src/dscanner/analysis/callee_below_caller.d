module dscanner.analysis.callee_below_caller;

import dscanner.analysis.base;
import dmd.visitor;
import dmd.identifier : Identifier;
import dmd.root.array : peekSlice;
import dmd.visitor.transitive;
import std.algorithm.searching : canFind;
import std.format : format;

private string identifierText(Identifier identifier)
{
	return identifier.toString().idup;
}

/// Declaration and call information used to order module functions.
struct ModuleFunction
{
	/// Identifier used to match calls.
	string name;

	/// Byte range of the declared name.
	size_t[2] nameOffsets;

	/// Identifiers called from the function body.
	string[] calledNames;

	/// Whether this declaration represents an aggregate.
	bool isAggregate;

	/// Collects named parameters for shadowing checks.
	static string[] parameterNames(Parameter)(Parameter[] parameters)
	{
		import std.array : appender;

		auto names = appender!(string[])();

		foreach (parameter; parameters)
		{
			if (parameter.ident !is null)
			{
				names.put(identifierText(parameter.ident));
			}
		}

		return names.data;
	}
}

/// A function declared before its first caller.
struct MisplacedCallee
{
	/// Identifier of the function to move.
	string name;

	/// Byte range of the misplaced name.
	size_t[2] nameOffsets;

	/// Earliest function that calls this one.
	string firstCaller;

	/// Byte range of the caller's name.
	size_t[2] callerNameOffsets;
}

/// Finds functions declared before their first caller.
MisplacedCallee[] misplacedCallees(const ModuleFunction[] functions)
{
	MisplacedCallee[] misplaced;

	misplaced.reserve(functions.length);

	foreach (calleeIndex, callee; functions)
	{
		const isFirstOverload = CallerIndex.namedFunctionCount(functions[0 .. calleeIndex], callee.name) == 0;
		const isCalledByAggregate = CallerIndex.hasAggregateCaller(functions, callee.name);

		if (!isFirstOverload || callee.isAggregate || isCalledByAggregate)
		{
			continue;
		}

		const callerIndex = firstCallerIndex(functions, callee.name);
		const isCalledFromBelow = callerIndex > cast(ptrdiff_t) calleeIndex;

		if (!isCalledFromBelow)
		{
			continue;
		}

		const caller = functions[callerIndex];

		if (!isMutuallyRecursive(functions, callee.name, caller.name))
		{
			misplaced ~= MisplacedCallee(callee.name, callee.nameOffsets, caller.name, caller.nameOffsets);
		}
	}

	return misplaced;
}

private struct CallerIndex
{
	static size_t namedFunctionCount(Function)(const Function[] functions, string name)
	{
		size_t matches;

		foreach (entry; functions)
		{
			matches += entry.name == name;
		}

		return matches;
	}

	static bool hasAggregateCaller(const ModuleFunction[] functions, string name)
	{
		foreach (caller; functions)
		{
			if (caller.isAggregate && caller.calledNames.canFind(name))
			{
				return true;
			}
		}

		return false;
	}
}

/// Finds the earliest declaration calling the given name.
ptrdiff_t firstCallerIndex(const ModuleFunction[] functions, string calleeName)
{
	foreach (index, caller; functions)
	{
		if (caller.name != calleeName && caller.calledNames.canFind(calleeName))
		{
			return index;
		}
	}

	return -1;
}

/// Tests whether the two functions call each other.
bool isMutuallyRecursive(const ModuleFunction[] functions, string calleeName, string callerName)
{
	foreach (callee; functions)
	{
		if (callee.name == calleeName && callee.calledNames.canFind(callerName))
		{
			return true;
		}
	}

	return false;
}

/// Replacements that move the callee's lines to right after its caller, or null when the move is not safe
AutoFix[] moveBelowCaller(const(char)[] source, size_t[2] calleeName, size_t[2] callerName)
{
	const callee = functionLines(source, calleeName[0]);
	const callerEnd = functionEnd(source, callerName[0]);
	const isSafe = callerEnd != size_t.max && callee[1] != size_t.max
		&& isAtModuleLevel(source, callee[0]) && isAtModuleLevel(source, callerName[0])
		&& !crossesLabel(source, callee[1], callerEnd);

	if (!isSafe)
	{
		return null;
	}

	const removalEnd = DeclarationLines.isBlankLine(DeclarationLines.lineAt(source, callee[1]))
		? DeclarationLines.lineEndAfter(source, callee[1]) : callee[1];
	const insertion = DeclarationLines.lineEndAfter(source, callerEnd);
	return [AutoFix.replacement([callee[0], removalEnd], "", "Move below its first caller")
		.concat(AutoFix.insertionAt(insertion, "\n" ~ source[callee[0] .. callee[1]].idup))];
}

/// Whether the declaration at `offset` sits directly in the module, outside any `{ }` block
bool isAtModuleLevel(const(char)[] source, size_t offset)
{
	import dmd.tokens : TOK;
	import dscanner.analysis.source_range : tokensFrom;

	ptrdiff_t depth;

	foreach (token; tokensFrom(source, 0))
	{
		if (token.start >= offset)
		{
			break;
		}

		depth += token.value == TOK.leftCurly;
		depth -= token.value == TOK.rightCurly;
	}

	return depth == 0;
}

/// Whether the module text between `start` and `end` has an attribute label such as `private:` that a moved function would cross
bool crossesLabel(const(char)[] source, size_t start, size_t end)
{
	import dmd.tokens : TOK;
	import dscanner.analysis.source_range : tokensFrom;

	size_t depth;
	bool statementAllowsColon;

	foreach (token; tokensFrom(source, start))
	{
		if (token.start >= end)
		{
			return false;
		}

		if (depth == 0 && token.value == TOK.colon && !statementAllowsColon)
		{
			return true;
		}

		import std.algorithm : among;

		if (depth == 0 && token.value.among!(TOK.import_, TOK.enum_, TOK.class_,
			TOK.interface_, TOK.struct_, TOK.union_))
		{
			statementAllowsColon = true;
		}

		const isOpening = token.value == TOK.leftParenthesis || token.value == TOK.leftBracket
			|| token.value == TOK.leftCurly;
		depth += isOpening;
		const isClosing = token.value == TOK.rightParenthesis || token.value == TOK.rightBracket
			|| token.value == TOK.rightCurly;
		depth -= isClosing;

		if (depth == 0 && (token.value == TOK.semicolon || token.value == TOK.rightCurly))
		{
			statementAllowsColon = false;
		}
	}

	return false;
}

/// Offset after the body of the function named at `nameOffset`, or `size_t.max` when it has contracts
size_t functionEnd(const(char)[] source, size_t nameOffset)
{
	import dmd.tokens : TOK;
	import dscanner.analysis.source_range : balancedEnd, tokensFrom;

	size_t depth;

	foreach (token; tokensFrom(source, nameOffset))
	{
		const isOpening = token.value == TOK.leftParenthesis || token.value == TOK.leftBracket;
		const isClosing = token.value == TOK.rightParenthesis || token.value == TOK.rightBracket;
		depth += isOpening;
		depth -= isClosing;

		if (depth > 0)
		{
			continue;
		}

		if (token.value == TOK.semicolon)
		{
			return token.end;
		}

		if (token.value == TOK.in_ || token.value == TOK.out_ || token.value == TOK.do_)
		{
			return size_t.max;
		}

		if (token.value == TOK.leftCurly)
		{
			return balancedEnd(source, token.start, token.start);
		}
	}

	return size_t.max;
}

/// `[start, end)` of whole lines holding the function named at `nameOffset`, with the comments right above it
size_t[2] functionLines(const(char)[] source, size_t nameOffset)
{
	import dscanner.analysis.source_range : lineStartOf;
	import std.string : strip;

	auto start = lineStartOf(source, DeclarationLines.declarationStartOutsideComments(source, nameOffset));

	while (start > 0 && DeclarationLines.isCommentLine(DeclarationLines.lineBefore(source, start)))
	{
		const opening = DeclarationLines.commentStart(source, start - 1);
		const openingLine = lineStartOf(source, opening);
		const isOwnLine = source[openingLine .. opening].strip.length == 0;

		if (!isOwnLine)
		{
			break;
		}

		start = openingLine;
	}

	return [start, DeclarationLines.lineEndAfter(source, functionEnd(source, nameOffset))];
}

private struct DeclarationLines
{
	/// Start of the comment whose last line ends at `lineEnd`: the opening `/*` or `/+` of a block comment, or the line itself
	static size_t commentStart(const(char)[] source, size_t lineEnd)
	{
		import dscanner.analysis.source_range : lineStartOf;
		import std.algorithm.searching : endsWith;
		import std.string : lastIndexOf, stripRight;

		const line = source[0 .. lineEnd].stripRight;
		const opening = line.endsWith("*/") ? "/*" : line.endsWith("+/") ? "/+" : null;

		if (opening is null)
		{
			return lineStartOf(source, lineEnd);
		}

		const openingOffset = source[0 .. lineEnd].lastIndexOf(opening);
		return openingOffset < 0 ? lineEnd : openingOffset;
	}

	/// First token of the declaration named at `nameOffset`: the token after the last `{`, `}`, `;` or `:` before it, ignoring comments
	static size_t declarationStartOutsideComments(const(char)[] source, size_t nameOffset)
	{
		import dmd.tokens : TOK;
		import dscanner.analysis.source_range : tokensFrom;

		size_t start;
		bool startsNext = true;

		foreach (token; tokensFrom(source, 0))
		{
			if (token.start >= nameOffset)
			{
				break;
			}

			if (startsNext)
			{
				start = token.start;
			}

			startsNext = token.value == TOK.leftCurly || token.value == TOK.rightCurly
				|| token.value == TOK.semicolon || token.value == TOK.colon;
		}

		return start;
	}

	static const(char)[] lineAt(const(char)[] source, size_t start)
	{
		import std.string : indexOf;

		const end = source[start .. $].indexOf('\n');
		return end < 0 ? source[start .. $] : source[start .. start + end];
	}

	static const(char)[] lineBefore(const(char)[] source, size_t lineStart)
	{
		import dscanner.analysis.source_range : lineStartOf;

		return source[lineStartOf(source, lineStart - 1) .. lineStart - 1];
	}

	static size_t lineEndAfter(const(char)[] source, size_t offset)
	{
		import std.string : indexOf;

		if (offset >= source.length)
		{
			return source.length;
		}

		const end = source[offset .. $].indexOf('\n');
		return end < 0 ? source.length : offset + end + 1;
	}

	static bool isBlankLine(const(char)[] line)
	{
		import std.string : strip;

		return line.strip.length == 0;
	}

	static bool isCommentLine(const(char)[] line)
	{
		import std.algorithm.searching : endsWith, startsWith;
		import std.string : stripLeft;

		const text = line.stripLeft;
		return startsWith(text, "//", "/*", "/+")
			|| endsWith(text, "*/", "+/");
	}
}

/// Flags module functions defined before their first caller, treating UFCS names as possible module functions.
extern (C++) final class CalleeBelowCallerCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"callee_below_caller_check";

	enum string KEY = "dscanner.style.callee_below_caller";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.Module mod)
	{
		auto collector = new ModuleFunctionCollector!AST;
		mod.accept(collector);

		auto misplaced = misplacedCallees(collector.functions);
		// moves interact when they share a caller or neighbour each other, so one runs per pass
		bool hasOfferedMove;

		foreach (callee; misplaced)
		{
			const hasOverloads = CallerIndex.namedFunctionCount(collector.functions, callee.name) > 1;
			const callerMovesToo = CallerIndex.namedFunctionCount(misplaced, callee.firstCaller) > 0;
			auto fixes = hasOverloads || callerMovesToo || hasOfferedMove
				? null
				: moveBelowCaller(source, callee.nameOffsets, callee.callerNameOffsets);
			hasOfferedMove = hasOfferedMove || fixes.length > 0;
			addErrorMessage(callee.nameOffsets, KEY,
				format!"Function `%s` is declared above its first caller `%s`; move it below."(
					callee.name, callee.firstCaller), fixes);
		}
	}
}

extern (C++) private final class ModuleFunctionCollector(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	ModuleFunction[] functions;

	/// A function an aggregate's methods call is shared with that type, so free callers below it do not place it
	override void visit(AST.StructDeclaration declaration)
	{
		collectAggregate(declaration);
	}

	override void visit(AST.ClassDeclaration declaration)
	{
		collectAggregate(declaration);
	}

	override void visit(AST.UnionDeclaration declaration)
	{
		collectAggregate(declaration);
	}

	override void visit(AST.InterfaceDeclaration) {}

	override void visit(AST.UnitTestDeclaration) {}

	// the functions declared inside a lambda are local ones, which must stay above their callers
	override void visit(AST.FuncLiteralDeclaration) {}

	// `version (unittest)` code is test code, like a unittest block
	override void visit(AST.ConditionalDeclaration declaration)
	{
		auto version_ = declaration.condition ? declaration.condition.isVersionCondition() : null;
		const isTestOnly = version_ !is null && version_.ident !is null && version_.ident.toString() == "unittest";

		if (!isTestOnly)
		{
			return super.visit(declaration);
		}

		foreach (member; declaration.elsedecl ? (*declaration.elsedecl)[] : null)
		{
			member.accept(this);
		}
	}

	override void visit(AST.TemplateDeclaration declaration)
	{
		const isEponymous = declaration.members.length == 1
			&& ((*declaration.members)[0].isFuncDeclaration() !is null
				|| (*declaration.members)[0].isAggregateDeclaration() !is null)
			&& (*declaration.members)[0].ident == declaration.ident;

		if (isEponymous)
		{
			(*declaration.members)[0].accept(this);
		}
	}

	override void visit(AST.FuncDeclaration func)
	{
		auto callCollector = new CalledNameCollector!AST;
		func.accept(callCollector);
		const name = identifierText(func.ident);
		const start = func.loc.fileOffset;
		functions ~= ModuleFunction(name, [start, start + name.length], callCollector.calledNames);
	}

	extern (D) private void collectAggregate(AST.AggregateDeclaration aggregate)
	{
		if (aggregate.ident is null)
		{
			return;
		}

		auto callCollector = new CalledNameCollector!AST;

		foreach (member; aggregate.members ? (*aggregate.members)[] : null)
		{
			member.accept(callCollector);
		}

		const name = identifierText(aggregate.ident);
		const start = aggregate.loc.fileOffset;
		functions ~= ModuleFunction(name, [start, start + name.length], callCollector.calledNames, isAggregate: true);
	}
}

extern (C++) private final class CalledNameCollector(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	string[] calledNames;
	string[] localNames;

	override void visit(AST.FuncDeclaration func)
	{
		localNames ~= identifierText(func.ident);
		const scopeStart = localNames.length;
		scope (success) localNames.length = scopeStart;
		auto parameters = func.type.isTypeFunction().parameterList.parameters.peekSlice();
		localNames ~= ModuleFunction.parameterNames(parameters);
		super.visit(func);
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
		scope (success) localNames.length = scopeStart;
		localNames ~= ModuleFunction.parameterNames((*statement.parameters)[]);
		super.visit(statement);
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
		{
			calledNames ~= name;
		}

		super.visit(call);
	}

	extern (D) private static string calleeName(AST.Expression callee)
	{
		if (auto identifier = callee.isIdentifierExp())
		{
			return identifierText(identifier.ident);
		}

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
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD, assertAutoFix,
		withSingleFixesApplied;


	StaticAnalysisConfig sac = disabledConfig();
	sac.callee_below_caller_check = Check.enabled;

	// local functions must be declared before use, also inside a module level lambda
	assertAnalyzerWarnings(q{
		alias suite = Spec!({
			void linkTo(string id) {}

			void linkToArticle(string id)
			{
				linkTo(id);
			}
		});
	}c, sac);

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
		struct Index
		{
			bool ensure() { return keysOf(name) == expected; }
		}

		string keysOf(string name) { return name; }

		Index[] indexes() { return [Index(keysOf("a"))]; }

		Point make() { return Point(1, 2); }

		struct Point
		{
			int x;
			int y;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		string keysOf(string name) { return name; }

		class Index(T)
		{
			bool ensure() { return keysOf(name) == expected; }
		}

		Index!int[] indexes() { return [new Index!int(keysOf("a"))]; }

		string unshared() { return ""; } /+
		       ^^^^^^^^ [warn]: Function `unshared` is declared above its first caller `last`; move it below. +/

		void last() { unshared(); }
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

	enum expectedMessage = "Function `inAttributeBlock` is declared above its first caller `main`; move it below.";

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
			     ^^^^^^^^^^^^^^^^ [warn]: %s +/
		}

		void main()
		{
			inVersion();
			inStaticIf();
			inAttributeBlock();
		}
	}c.format(
		expectedMessage,
	), sac);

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
		void render() {}

		unittest
		{
			renderedForTest();
		}

		version (unittest)
		{
			void renderedForTest()
			{
				render();
			}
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

	assertAutoFix(q{
/// Adds one
int increment(int value) // fix
{
	return value + 1;
}

/// Adds two
int addTwo(int value)
{
	return increment(increment(value));
}
}c, q{
/// Adds two
int addTwo(int value)
{
	return increment(increment(value));
}

/// Adds one
int increment(int value) // fix
{
	return value + 1;
}
}c, sac);

	assertAnalyzerWarnings(q{
int increment(int value) /+
    ^^^^^^^^^ [warn]: Function `increment` is declared above its first caller `addTwo`; move it below. +/
{
	return value + 1;
}

private:

int addTwo(int value)
{
	return increment(value);
}
}c, sac);

	enum labelledModule = q{
int increment(int value)
{
	return value + 1;
}

private:

int addTwo(int value)
{
	return increment(value);
}
};
	assert(withSingleFixesApplied(labelledModule, sac) == labelledModule);

	assertAutoFix(q{
/**
  Adds one
*/
int increment(int value) // fix
{
	return value + 1;
}

int addTwo(int value)
{
	return increment(increment(value));
}
}c, q{
int addTwo(int value)
{
	return increment(increment(value));
}

/**
  Adds one
*/
int increment(int value) // fix
{
	return value + 1;
}
}c, sac);

	assertAutoFix(q{
/**
  Returns a block like:
  ---
  type A {
  }
  ---
*/
int increment(int value) // fix
{
	return value + 1;
}

int addTwo(int value)
{
	return increment(increment(value));
}
}c, q{
int addTwo(int value)
{
	return increment(increment(value));
}

/**
  Returns a block like:
  ---
  type A {
  }
  ---
*/
int increment(int value) // fix
{
	return value + 1;
}
}c, sac);
}
