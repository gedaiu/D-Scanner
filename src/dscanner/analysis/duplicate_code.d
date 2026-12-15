module dscanner.analysis.duplicate_code;

import dscanner.analysis.base;
import dscanner.analysis.source_range : balancedEnd, endsLineBreak, tokenAt;
import dmd.tokens : TOK;

/// A subtree or statement window that is a candidate for being a copy of another one.
struct Fingerprint
{
	/// Structure of the code, without names and, optionally, literal values.
	ulong hash;
	size_t nodeCount;
	/// Position of the first node in the pre-order numbering of the module.
	size_t nodeStart;
	/// Byte offsets `[start, end)` of the code in its file.
	size_t[2] offsets;
	/// Range `[begin, end)` of the module's `names` that appear in the code.
	size_t[2] names;
}

/// Everything the clone search needs to know about one module, without keeping its AST.
struct ModuleFingerprints
{
	string fileName;
	size_t[] lineStarts;
	string[] names;
	Fingerprint[] fingerprints;
}

/// Where a clone was found.
struct CloneSite
{
	size_t moduleIndex;
	Fingerprint fingerprint;
}

/// Two places holding the same code, up to renaming.
struct Clone
{
	CloneSite[2] sites;
}

/// Which pairs of copies `findClones` reports.
enum CloneScope
{
	withinModules,
	acrossModules,
}

private ulong mix(ulong seed, ulong value) @safe pure nothrow @nogc
{
	import core.bitop : rol;

	return (rol(seed, 5) ^ value) * 0x9E3779B97F4A7C15;
}

/// Builds fingerprints while a tree is walked: `enter` a node, describe it, then `leave` it.
struct FingerprintBuilder
{
	enum Role
	{
		expression,
		statement,
		statementList,
	}

	size_t minNodes;
	bool ignoreLiterals;
	size_t delegate(size_t start, size_t lastOffset) statementEnd;

	string[] names;
	Fingerprint[] fingerprints;

	private struct Child
	{
		Fingerprint fingerprint;
		size_t start, lastOffset;
	}

	private struct Frame
	{
		Role role;
		ulong hash;
		size_t nodeStart, start, lastOffset, namesBegin, childCount;
		Child[] children;
	}

	private Frame[] frames;
	private size_t nodeCounter;

	void enter(ulong kind, Role role, size_t offset)
	{
		const hasOffset = offset != size_t.max;
		frames ~= Frame(role, kind, nodeCounter++, offset, hasOffset ? offset : 0, names.length);
	}

	/// Folds a fact about the current node, such as an operator, into its hash.
	void flag(ulong value)
	{
		frames[$ - 1].hash = mix(frames[$ - 1].hash, value);
	}

	/// Folds a literal value into the hash of the current node, unless literals are ignored.
	void literal(ulong value)
	{
		if (!ignoreLiterals)
			flag(value);
	}

	void name(string identifier)
	{
		names ~= identifier;
	}

	void leave()
	{
		auto frame = frames[$ - 1];
		frames.length--;

		frame.hash = mix(frame.hash, frame.childCount);
		const nodeCount = nodeCounter - frame.nodeStart;
		auto finished = Fingerprint(frame.hash, nodeCount, frame.nodeStart, [frame.start, frame.start],
			[frame.namesBegin, names.length]);

		if (frame.role == Role.statementList)
			addWindows(frame.children);
		if (frame.role != Role.expression && frame.start != size_t.max && nodeCount >= minNodes)
		{
			finished.offsets[1] = statementEnd(frame.start, frame.lastOffset);
			fingerprints ~= finished;
		}

		if (frames.length == 0)
			return;

		auto parent = &frames[$ - 1];
		parent.hash = mix(parent.hash, finished.hash);
		parent.childCount++;
		if (frame.lastOffset > parent.lastOffset)
			parent.lastOffset = frame.lastOffset;
		if (parent.role == Role.statementList)
			parent.children ~= Child(finished, frame.start, frame.lastOffset);
	}

	private void addWindows(Child[] statements)
	{
		enum windowSeed = 0x57A7E5;

		foreach (first; 0 .. statements.length)
		{
			size_t last = first;
			size_t nodeCount = statements[first].fingerprint.nodeCount;
			ulong hash = mix(windowSeed, statements[first].fingerprint.hash);
			while (last + 1 < statements.length && (last == first || nodeCount < minNodes))
			{
				last++;
				nodeCount += statements[last].fingerprint.nodeCount;
				hash = mix(hash, statements[last].fingerprint.hash);
			}
			if (last == first || nodeCount < minNodes)
				continue;

			const begin = statements[first];
			const end = statements[last];
			fingerprints ~= Fingerprint(hash, nodeCount, begin.fingerprint.nodeStart,
				[begin.start, statementEnd(end.start, end.lastOffset)],
				[begin.fingerprint.names[0], end.fingerprint.names[1]]);
		}
	}
}

/// Whether `first` can be turned into `second` by renaming each name to exactly one other name.
bool isOneToOneRenaming(const string[] first, const string[] second) @safe pure
{
	if (first.length != second.length)
		return false;

	string[string] forward, backward;
	foreach (index, name; first)
	{
		const other = second[index];
		if (forward.require(name, other) != other || backward.require(other, name) != name)
			return false;
	}
	return true;
}

private bool overlaps(const size_t[2] first, const size_t[2] second) @safe pure nothrow @nogc
{
	return first[0] < second[1] && second[0] < first[1];
}

private bool contains(const size_t[2] outer, const size_t[2] inner) @safe pure nothrow @nogc
{
	return outer[0] <= inner[0] && inner[1] <= outer[1];
}

private const(string)[] namesOf(const ModuleFingerprints[] modules, const CloneSite site)
{
	return modules[site.moduleIndex].names[site.fingerprint.names[0] .. site.fingerprint.names[1]];
}

private bool isVerifiedPair(const ModuleFingerprints[] modules, const CloneSite first, const CloneSite second)
{
	const isSameCode = first.fingerprint.nodeCount == second.fingerprint.nodeCount;
	const isOverlapping = first.moduleIndex == second.moduleIndex
		&& overlaps(first.fingerprint.offsets, second.fingerprint.offsets);
	return isSameCode && !isOverlapping && isOneToOneRenaming(namesOf(modules, first), namesOf(modules, second));
}

private bool isInScope(CloneScope cloneScope, const CloneSite first, const CloneSite second)
{
	const isSameModule = first.moduleIndex == second.moduleIndex;
	return cloneScope == CloneScope.withinModules ? isSameModule : !isSameModule;
}

private bool isBefore(const CloneSite first, const CloneSite second)
{
	return first.moduleIndex != second.moduleIndex
		? first.moduleIndex < second.moduleIndex
		: first.fingerprint.offsets[0] < second.fingerprint.offsets[0];
}

/// Finds the pairs of copies among the fingerprints of `modules` that `cloneScope` asks for.
Clone[] findClones(const ModuleFingerprints[] modules, CloneScope cloneScope)
{
	import std.algorithm : sort;

	CloneSite[][ulong] groups;
	foreach (moduleIndex, module_; modules)
		foreach (fingerprint; module_.fingerprints)
			groups[fingerprint.hash] ~= CloneSite(moduleIndex, fingerprint);

	Clone[] clones;
	foreach (group; groups.byValue)
	{
		group.sort!isBefore;
		foreach (index, later; group)
			foreach (earlier; group[0 .. index])
			{
				if (!isInScope(cloneScope, earlier, later) || !isVerifiedPair(modules, earlier, later))
					continue;
				clones ~= Clone([earlier, later]);
				break;
			}
	}

	clones.sort!((a, b) => isBefore(a.sites[0], b.sites[0]) || (!isBefore(b.sites[0], a.sites[0])
		&& isBefore(a.sites[1], b.sites[1])));
	return dropContained(mergeOverlapping(clones, modules));
}

private long nodeShift(const CloneSite first, const CloneSite second)
{
	return cast(long) second.fingerprint.nodeStart - cast(long) first.fingerprint.nodeStart;
}

private bool isAdjacent(const CloneSite first, const CloneSite second)
{
	const firstEnd = first.fingerprint.nodeStart + first.fingerprint.nodeCount;
	const secondEnd = second.fingerprint.nodeStart + second.fingerprint.nodeCount;
	return first.moduleIndex == second.moduleIndex
		&& second.fingerprint.nodeStart <= firstEnd && first.fingerprint.nodeStart <= secondEnd;
}

private CloneSite spanning(const CloneSite first, const CloneSite second)
{
	import std.algorithm : max, min;

	const firstPrint = first.fingerprint;
	const secondPrint = second.fingerprint;
	const nodeStart = min(firstPrint.nodeStart, secondPrint.nodeStart);
	const nodeEnd = max(firstPrint.nodeStart + firstPrint.nodeCount, secondPrint.nodeStart + secondPrint.nodeCount);
	return CloneSite(first.moduleIndex, Fingerprint(0, nodeEnd - nodeStart, nodeStart,
		[min(firstPrint.offsets[0], secondPrint.offsets[0]), max(firstPrint.offsets[1], secondPrint.offsets[1])],
		[min(firstPrint.names[0], secondPrint.names[0]), max(firstPrint.names[1], secondPrint.names[1])]));
}

/// Joins the clones that continue each other, such as overlapping statement windows
private Clone[] mergeOverlapping(Clone[] clones, const ModuleFingerprints[] modules)
{
	Clone[] merged;
	foreach (clone; clones)
	{
		bool isAbsorbed;
		foreach (ref known; merged)
		{
			const isSameShift = nodeShift(known.sites[0], clone.sites[0]) == nodeShift(known.sites[1], clone.sites[1]);
			if (!isSameShift || !isAdjacent(known.sites[0], clone.sites[0]) || !isAdjacent(known.sites[1], clone.sites[1]))
				continue;
			const combined = Clone([spanning(known.sites[0], clone.sites[0]), spanning(known.sites[1], clone.sites[1])]);
			if (!isVerifiedPair(modules, combined.sites[0], combined.sites[1]))
				continue;
			known = combined;
			isAbsorbed = true;
			break;
		}
		if (!isAbsorbed)
			merged ~= clone;
	}
	return merged;
}

private bool isInside(const CloneSite outer, const CloneSite inner)
{
	return outer.moduleIndex == inner.moduleIndex && contains(outer.fingerprint.offsets, inner.fingerprint.offsets);
}

private Clone[] dropContained(Clone[] clones)
{
	import std.algorithm : canFind, filter, map;
	import std.array : array;
	import std.range : enumerate;

	bool isContainedInAnother(size_t index, Clone clone)
	{
		return clones.enumerate.canFind!((other)
		{
			const isInsideOther = isInside(other.value.sites[0], clone.sites[0])
				&& isInside(other.value.sites[1], clone.sites[1]);
			const isSameAsOther = isInside(clone.sites[0], other.value.sites[0])
				&& isInside(clone.sites[1], other.value.sites[1]);
			return other.index != index && isInsideOther && (!isSameAsOther || other.index < index);
		});
	}

	return clones.enumerate.filter!(entry => !isContainedInAnother(entry.index, entry.value))
		.map!"a.value".array;
}

/// Where a copy was found and where its twin is.
struct CloneWarning
{
	size_t moduleIndex;
	size_t[2] offsets;
	size_t twinModuleIndex;
	size_t twinOffset;
}

CloneWarning[] warningsFor(const Clone[] clones)
{
	CloneWarning[] warnings;
	bool[size_t[3]] seen;
	foreach (clone; clones)
		foreach (side; 0 .. 2)
		{
			const site = clone.sites[side];
			const twin = clone.sites[1 - side];
			const size_t[3] key = [site.moduleIndex, site.fingerprint.offsets[0], site.fingerprint.offsets[1]];
			if (key in seen)
				continue;
			seen[key] = true;
			warnings ~= CloneWarning(site.moduleIndex, site.fingerprint.offsets, twin.moduleIndex,
				twin.fingerprint.offsets[0]);
		}
	return warnings;
}

/// 1-based line and byte column of `offset`.
size_t[2] positionIn(const size_t[] lineStarts, size_t offset) @safe pure
{
	import std.range : assumeSorted;

	const line = lineStarts.assumeSorted.lowerBound(offset + 1).length;
	return [line, offset - lineStarts[line - 1] + 1];
}

/// Offsets where each line of `source` starts.
size_t[] lineStartsOf(const(char)[] source)
{
	size_t[] starts = [0];
	foreach (index; 0 .. source.length)
	{
		const isCarriageReturnOfPair = source[index] == '\r' && index + 1 < source.length && source[index + 1] == '\n';
		if (endsLineBreak(source, index) && !isCarriageReturnOfPair)
			starts ~= index + 1;
	}
	return starts;
}

enum string KEY = "dscanner.duplicate_code";
enum string CHECK_NAME = "duplicate_code_check";

/// One message for each place that `clones` reports, in the order of `modules`.
Message[] cloneMessages(const ModuleFingerprints[] modules, const Clone[] clones)
{
	import std.format : format;

	Message[] messages;
	foreach (warning; warningsFor(clones))
	{
		const source = modules[warning.moduleIndex];
		const twin = modules[warning.twinModuleIndex];
		const twinPosition = positionIn(twin.lineStarts, warning.twinOffset);
		const text = format!"Code duplicated at %s(%s:%s); extract a shared function."(twin.fileName,
			twinPosition[0], twinPosition[1]);
		const start = positionIn(source.lineStarts, warning.offsets[0]);
		const end = positionIn(source.lineStarts, warning.offsets[1]);
		const diagnostic = Message.Diagnostic.from(source.fileName, warning.offsets, [start[0], end[0]],
			[start[1], end[1]], text);
		messages ~= Message(diagnostic, KEY, CHECK_NAME);
	}
	return messages;
}

/// Gathers the fingerprints of every analysed module and reports the copies that span modules
class CloneCollector
{
	private ModuleFingerprints[] modules;

	void add(ModuleFingerprints module_)
	{
		modules ~= module_;
	}

	/// One set of messages for each module that holds a copy of code from another module.
	MessageSet[] messageSets()
	{
		import std.algorithm : filter;

		auto messages = cloneMessages(modules, findClones(modules, CloneScope.acrossModules));
		MessageSet[] sets;
		foreach (module_; modules)
		{
			auto ownMessages = messages.filter!(message => message.fileName == module_.fileName);
			if (ownMessages.empty)
				continue;
			auto set = new MessageSet;
			foreach (message; ownMessages)
				set.insert(message);
			sets ~= set;
		}
		return sets;
	}
}

/// The statement, expression, type and initializer classes the visitor can be asked to visit
private template FingerprintedNodes(AST)
{
	import std.meta : Filter, NoDuplicates, staticMap;
	import std.traits : Parameters;

	private alias parameterOf(alias overload) = Parameters!overload[0];

	private enum isFingerprinted(Node) = is(Node : AST.Statement) || is(Node : AST.Expression)
		|| is(Node : AST.Type) || is(Node : AST.Initializer);

	alias FingerprintedNodes = Filter!(isFingerprinted,
		NoDuplicates!(staticMap!(parameterOf, __traits(getOverloads, BaseAnalyzerDmd, "visit"))));
}

/// Reports blocks of code that appear more than once, even when the copies use different names
extern (C++) class DuplicateCodeCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"duplicate_code_check";

	private FingerprintBuilder builder;
	private const(void)*[] enteredNodes;
	private int bodyDepth;

	private CloneCollector cloneCollector;

	extern (D) this(string fileName, bool skipTests, int minCloneNodes, bool ignoreLiterals,
		CloneCollector cloneCollector = null)
	{
		super(fileName, skipTests);
		this.cloneCollector = cloneCollector;
		builder.minNodes = minCloneNodes;
		builder.ignoreLiterals = ignoreLiterals;
		builder.statementEnd = &statementEnd;
	}

	extern (D) private size_t statementEnd(size_t start, size_t lastOffset)
	{
		const end = balancedEnd(source, start, lastOffset);
		const next = tokenAt(source, end);
		return next.value == TOK.semicolon ? next.end : end;
	}

	static foreach (Node; FingerprintedNodes!AST)
		override void visit(Node node)
		{
			const isRepeatedVisit = enteredNodes.length && enteredNodes[$ - 1] is cast(const(void)*) node;
			if (bodyDepth == 0 || isRepeatedVisit)
				return super.visit(node);

			enteredNodes ~= cast(const(void)*) node;
			describe(node);
			super.visit(node);
			builder.leave();
			enteredNodes.length--;
		}

	override void visit(AST.VarDeclaration declaration)
	{
		if (bodyDepth == 0)
			return super.visit(declaration);

		builder.enter(FingerprintedNodes!AST.length, FingerprintBuilder.Role.expression, declaration.loc.fileOffset);
		builder.flag(declaration.storage_class);
		builder.name(declaration.ident.toString().idup);
		super.visit(declaration);
		builder.leave();
	}

	override void visit(AST.Parameter parameter)
	{
		if (bodyDepth == 0)
			return super.visit(parameter);

		builder.enter(FingerprintedNodes!AST.length + 1, FingerprintBuilder.Role.expression, size_t.max);
		builder.flag(parameter.storageClass);
		builder.flag(parameter.ident !is null);
		if (parameter.ident)
			builder.name(parameter.ident.toString().idup);
		super.visit(parameter);
		builder.leave();
	}

	extern (D) private void describe(Node)(Node node)
	{
		import std.meta : staticIndexOf;

		alias Role = FingerprintBuilder.Role;
		enum role = is(Node == AST.CompoundStatement) ? Role.statementList
			: is(Node : AST.Statement) ? Role.statement : Role.expression;

		size_t offset = size_t.max;
		static if (__traits(hasMember, Node, "loc"))
			if (node.loc.isValid)
				offset = node.loc.fileOffset;

		builder.enter(staticIndexOf!(Node, FingerprintedNodes!AST), role, offset);
		static if (__traits(hasMember, Node, "op"))
			builder.flag(node.op);
		static if (is(Node : AST.Type))
			builder.flag(node.ty);
		static if (is(Node == AST.IntegerExp) || is(Node == AST.RealExp) || is(Node == AST.StringExp))
			builder.literal(hashOf(node.toString()));
		static if (is(Node == AST.IdentifierExp) || is(Node == AST.DotIdExp) || is(Node == AST.TypeIdentifier))
			builder.name(node.ident.toString().idup);
	}

	override void visit(AST.Module module_)
	{
		super.visit(module_);
		if (builder.fingerprints.length == 0)
			return;
		auto modules = [ModuleFingerprints(fileName, lineStartsOf(source), builder.names, builder.fingerprints)];
		if (cloneCollector !is null)
			cloneCollector.add(modules[0]);
		foreach (message; cloneMessages(modules, findClones(modules, CloneScope.withinModules)))
			_messages.insert(message);
	}

	override void visitFuncBody(AST.FuncDeclaration func)
	{
		bodyDepth++;
		super.visitFuncBody(func);
		bodyDepth--;
	}
}

unittest
{
	import dscanner.analysis.config : Check, StaticAnalysisConfig, disabledConfig;

	StaticAnalysisConfig defaults;
	assert(defaults.duplicate_code_check == Check.disabled);
}

version (unittest)
{
	import dscanner.analysis.config : Check, StaticAnalysisConfig, disabledConfig;

	private StaticAnalysisConfig smallClones(int minCloneNodes = 10, bool ignoreLiterals = false)
	{
		StaticAnalysisConfig config = disabledConfig();
		config.duplicate_code_check = Check.enabled;
		config.min_clone_nodes = minCloneNodes;
		config.clone_ignore_literals = ignoreLiterals;
		return config;
	}

	private Message[] cloneMessagesOf(string code, bool skipTests)
	{
		import dmd.astcodegen : ASTCodegen;
		import dscanner.analysis.rundmd : parseDmdModule;
		import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
		import std.path : buildPath;
		import std.uuid : randomUUID;

		const scratchDir = buildPath(tempDir, "dscanner-test-" ~ randomUUID().toString());
		mkdirRecurse(scratchDir);
		scope (exit)
			rmdirRecurse(scratchDir);

		const fileName = buildPath(scratchDir, "test.d");
		write(fileName, code);
		auto check = new DuplicateCodeCheck!ASTCodegen(fileName, skipTests, 10, false);
		parseDmdModule(fileName, code).accept(check);
		return check.messages;
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		int total(int[] values)
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 2;
			return sum;
		}

		int score(int[] items)
		{
			int result = 0;
			foreach (item; items)
				result += item * 2;
			return result;
		}
	}c, smallClones(1000));
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		int total(int[] values)
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 2;
			return sum;
		}

		int firstPositive(int[] items)
		{
			foreach (item; items)
				if (item > 0)
					return item;
			return -1;
		}
	}c, smallClones());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		int sumTwice(int a, int b)
		{
			int first = a + b;
			return first * 2;
		}

		int doubleTwice(int x)
		{
			int second = x + x;
			return second * 2;
		}
	}c, smallClones(6));
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		int total(int[] values)
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 2;
			return sum;
		}
	}c, smallClones());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		int total(int[] values)
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 2;
			return sum;
		} /+
^^^ [warn]: Code duplicated at test.d(12:3); extract a shared function. +/

		int total2(int[] values)
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 2;
			return sum;
		} /+
^^^ [warn]: Code duplicated at test.d(3:3); extract a shared function. +/
	}c, smallClones());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		int total(int[] values, int limit)
		{
			int sum = 0;
			foreach (value; values)
				if (value > limit)
					sum += value * 2;
			return sum;
		} /+
^^^ [warn]: Code duplicated at test.d(13:3); extract a shared function. +/

		int score(int[] items, int threshold)
		{
			int result = 0;
			foreach (item; items)
				if (item > threshold)
					result += item * 2;
			return result;
		} /+
^^^ [warn]: Code duplicated at test.d(3:3); extract a shared function. +/
	}c, smallClones());
}

version (unittest)
{
	private enum string twoIdenticalUnittests = q{
		unittest
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 2;
			assert(sum == 4);
		}

		unittest
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 2;
			assert(sum == 4);
		}
	};
}

unittest
{
	assert(cloneMessagesOf(twoIdenticalUnittests, true).length == 0);
}

unittest
{
	assert(cloneMessagesOf(twoIdenticalUnittests, false).length == 2);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		int first(int[] values)
		{
			int unrelated = 1;
			int sum = 0;
			foreach (value; values)
				sum += value * 2;
			return sum; /+
^^^^^^^^^^^^^^ [warn]: Code duplicated at test.d(15:4); extract a shared function. +/
		}

		int second(int[] items, int other)
		{
			other = 7;
			int result = 0;
			foreach (item; items)
				result += item * 2;
			return result; /+
^^^^^^^^^^^^^^^^^ [warn]: Code duplicated at test.d(5:4); extract a shared function. +/
		}
	}c, smallClones());
}

version (unittest)
{
	private enum string copiesWithDifferentLiterals = q{
		int total(int[] values)
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 2;
			return sum;
		}

		int total2(int[] values)
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 3;
			return sum;
		}
	};
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(copiesWithDifferentLiterals, smallClones());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		int total(int[] values)
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 2;
			return sum;
		} /+
^^^ [warn]: Code duplicated at test.d(12:3); extract a shared function. +/

		int total2(int[] values)
		{
			int sum = 0;
			foreach (value; values)
				sum += value * 3;
			return sum;
		} /+
^^^ [warn]: Code duplicated at test.d(3:3); extract a shared function. +/
	}c, smallClones(10, true));
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		int pickSecond()
		{
			int a = 1;
			int b = 2;
			return b;
		}

		int pickFirst()
		{
			int x = 1;
			int y = 2;
			return x;
		}
	}c, smallClones(11));
}

version (unittest)
{
	private enum string moduleWithTotal = q{
int total(int[] values)
{
	int sum = 0;
	foreach (value; values)
		sum += value * 2;
	return sum;
}
};

	private enum string moduleWithScore = q{
int score(int[] items)
{
	int result = 0;
	foreach (item; items)
		result += item * 2;
	return result;
}
};

	private MessageSet[] crossModuleSets(string[] moduleSources)
	{
		import dmd.astcodegen : ASTCodegen;
		import dscanner.analysis.rundmd : analyzeDmd, parseDmdModule;
		import dscanner.utils : getModuleName;
		import std.conv : to;
		import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
		import std.path : buildPath;
		import std.uuid : randomUUID;

		const scratchDir = buildPath(tempDir, "dscanner-test-" ~ randomUUID().toString());
		mkdirRecurse(scratchDir);
		scope (exit)
			rmdirRecurse(scratchDir);

		auto collector = new CloneCollector;
		foreach (index, code; moduleSources)
		{
			const fileName = buildPath(scratchDir, "module" ~ index.to!string ~ ".d");
			write(fileName, code);
			auto parsed = parseDmdModule(fileName, code);
			analyzeDmd(fileName, parsed, getModuleName(parsed.md), smallClones(), collector);
		}
		return collector.messageSets;
	}
}

unittest
{
	assert(crossModuleSets([moduleWithTotal]).length == 0);
}

unittest
{
	import std.algorithm : endsWith;
	import std.array : array;

	auto sets = crossModuleSets([moduleWithTotal, moduleWithScore]);

	assert(sets.length == 2);
	auto first = sets[0][].array;
	auto second = sets[1][].array;
	assert(first.length == 1 && first[0].message.endsWith("module1.d(3:1); extract a shared function."));
	assert(second.length == 1 && second[0].message.endsWith("module0.d(3:1); extract a shared function."));
	assert([first[0].startLine, first[0].startColumn, first[0].endLine, first[0].endColumn] == [3, 1, 8, 2]);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		T total(T)(T[] values)
		{
			T sum = 0;
			foreach (value; values)
				sum += value * 2;
			return sum;
		} /+
^^^ [warn]: Code duplicated at test.d(12:3); extract a shared function. +/

		T score(T)(T[] items)
		{
			T result = 0;
			foreach (item; items)
				result += item * 2;
			return result;
		} /+
^^^ [warn]: Code duplicated at test.d(3:3); extract a shared function. +/
	}c, smallClones());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		struct Counter
		{
			int sum;

			this(int[] values)
			{
				foreach (value; values)
					sum += value * 2;
				sum += 1;
			} /+
^^^^ [warn]: Code duplicated at test.d(15:4); extract a shared function. +/

			this(long[] items)
			{
				foreach (item; items)
					sum += item * 2;
				sum += 1;
			} /+
^^^^ [warn]: Code duplicated at test.d(7:4); extract a shared function. +/
		}
	}c, smallClones());
}
