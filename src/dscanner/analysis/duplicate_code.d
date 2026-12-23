module dscanner.analysis.duplicate_code;

import std.exception : enforce;
import dscanner.analysis.base;
import dscanner.analysis.source_range : balancedEnd, endsLineBreak, tokenAfter, tokenAt;
import dmd.tokens : TOK;

/// Selects whether literal values participate in clone matching.
enum CloneLiterals
{
	/// Require matching literal values.
	compare,
	/// Match nodes regardless of literal values.
	ignore
}

/// A subtree or statement window that is a candidate for being a copy of another one.
struct Fingerprint
{
	/// Structure of the code, without names and, optionally, literal values.
	ulong hash;

	/// Number of AST nodes represented by this fingerprint.
	size_t nodeCount;

	/// Position of the first node in the pre-order numbering of the module.
	size_t nodeStart;

	/// Byte offsets `[start, end)` of the code in its file.
	size_t[2] offsets;

	/// Range `[begin, end)` of the module's `names` that appear in the code.
	size_t[2] names;

	/// Range `[begin, end)` of the module's `literals` that appear in the code.
	size_t[2] literals;

	/// `nodeStart` of the statement list that holds the code, or `size_t.max` outside of one.
	size_t container = size_t.max;

	/// First node beyond the subtree in preorder traversal.
	size_t nodeEnd() const
	{
		return nodeStart + nodeCount;
	}

	/// Covers this fingerprint and another fragment in the same container.
	Fingerprint spanning(const Fingerprint other) const
	{
		import std.algorithm : max, min;

		static size_t[2] covering(size_t[2] first, size_t[2] second)
		{
			return [min(first[0], second[0]), max(first[1], second[1])];
		}

		const start = min(nodeStart, other.nodeStart);
		return Fingerprint(0, max(nodeEnd, other.nodeEnd) - start, start, covering(offsets, other.offsets),
			covering(names, other.names), covering(literals, other.literals), container);
	}

}

/// Everything the clone search needs to know about one module, without keeping its AST.
struct ModuleFingerprints
{
	/// Path used to identify clone locations.
	string fileName;

	/// Byte offsets at which source lines begin.
	size_t[] lineStarts;

	/// Identifiers encountered in traversal order.
	string[] names;

	/// Literal values encountered in traversal order.
	string[] literals;

	/// Candidate subtrees and statement windows for this file.
	Fingerprint[] fingerprints;
}

/// Where a clone was found.
struct CloneSite
{
	/// Index into the analyzed modules.
	size_t moduleIndex;

	/// Subtree or statement window at this site.
	Fingerprint fingerprint;
}

/// Two places holding the same code, up to renaming.
struct Clone
{
	/// Locations of the two matching fragments.
	CloneSite[2] sites;
}

/// Which pairs of copies `findClones` reports.
enum CloneScope
{
	/// Restricts matching to pairs from the same module.
	withinModules,
	/// Allows pairs from distinct modules.
	acrossModules,
}

/// Builds fingerprints while a tree is walked: `enter` a node, describe it, then `leave` it.
struct FingerprintBuilder
{
	/// Controls how a node contributes to a clone candidate.
	enum Role
	{
		/// A value-producing syntax node.
		expression,
		/// A single executable statement.
		statement,
		/// A sequence eligible for statement window matching.
		statementList,
		/// An expression used as a function body.
		expressionBody,
	}

	/// Minimum candidate size counted in AST nodes.
	size_t minNodes;

	/// Whether different literal values can match.
	bool ignoreLiterals;

	/// Computes the source end for a completed statement.
	size_t delegate(size_t start, size_t lastOffset, FingerprintBuilder.Role role) statementEnd;

	/// Identifier stream shared by candidate slices.
	string[] names;

	/// Literal stream shared by candidate slices.
	string[] literals;

	/// Completed clone candidates.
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
		size_t nodeStart, start, lastOffset, namesBegin, literalsBegin, childCount, container;
		Child[] children;

		Fingerprint fingerprint(ref const FingerprintBuilder builder) const
		{
			return Fingerprint(FingerprintBuilder.mix(hash, childCount),
				builder.nodeCounter - nodeStart, nodeStart, [start, start],
				[namesBegin, builder.names.length], [literalsBegin, builder.literals.length], container);
		}

		void addChild(Child child)
		{
			import std.algorithm : max;

			hash = FingerprintBuilder.mix(hash, child.fingerprint.hash);
			childCount++;
			lastOffset = max(lastOffset, child.lastOffset);

			if (role == Role.statementList)
			{
				children ~= child;
			}
		}
	}

	/// Pending subtrees from root to active node.
	Frame[] frames;

	/// Number of nodes entered during the traversal.
	size_t nodeCounter;

	/// Begins accumulating a subtree of the given kind.
	void enter(ulong kind, Role role, size_t offset)
	{
		const hasOffset = offset != size_t.max;
		const container = frames.length == 0 ? size_t.max
			: frames[$ - 1].role == Role.statementList ? frames[$ - 1].nodeStart : frames[$ - 1].container;
		frames ~= Frame(role, kind, nodeCounter++, offset, hasOffset ? offset : 0, names.length, literals.length,
			0, container);
	}

	/// Folds a fact about the current node, such as an operator, into its hash.
	void flag(ulong value)
	{
		frames[$ - 1].hash = FingerprintBuilder.mix(frames[$ - 1].hash, value);
	}

	/// Folds a literal value into the hash of the current node and keeps it for verification, unless literals are ignored.
	void literal(string text)
	{
		if (ignoreLiterals)
		{
			return;
		}

		flag(hashOf(text));
		literals ~= text;
	}

	/// Records an identifier for later rename verification.
	void name(string identifier)
	{
		names ~= identifier;
	}

	/// Completes the active subtree and incorporates it into its parent.
	void leave()
	{
		auto frame = frames[$ - 1];
		frames.length--;

		if (frame.role == Role.statementList)
		{
			addWindows(frame.children, frame.nodeStart);
		}

		auto finished = frame.fingerprint(this);

		if (frame.role != Role.expression && frame.start != size_t.max && finished.nodeCount >= minNodes)
		{
			finished.offsets[1] = statementEnd(frame.start, frame.lastOffset, frame.role);
			fingerprints ~= finished;
		}

		if (frames.length == 0)
		{
			return;
		}

		frames[$ - 1].addChild(Child(finished, frame.start, frame.lastOffset));
	}

	private void addWindows(Child[] statements, size_t container)
	{
		enum windowSeed = 0x57A7E5;

		void addWindow(size_t first)
		{
			size_t last = first;
			size_t nodeCount = statements[first].fingerprint.nodeCount;
			ulong hash = FingerprintBuilder.mix(windowSeed, statements[first].fingerprint.hash);

			while (last + 1 < statements.length && (last == first || nodeCount < minNodes))
			{
				last++;
				nodeCount += statements[last].fingerprint.nodeCount;
				hash = FingerprintBuilder.mix(hash, statements[last].fingerprint.hash);
			}

			if (last == first || nodeCount < minNodes)
			{
				return;
			}

			const begin = statements[first];
			const end = statements[last];
			fingerprints ~= Fingerprint(hash, nodeCount, begin.fingerprint.nodeStart,
				[begin.start, statementEnd(end.start, end.lastOffset, Role.statement)],
				[begin.fingerprint.names[0], end.fingerprint.names[1]],
				[begin.fingerprint.literals[0], end.fingerprint.literals[1]], container);
		}

		foreach (first; 0 .. statements.length)
		{
			addWindow(first);
		}
	}

	/// Combines a node or child value with the running fingerprint.
	static ulong mix(ulong seed, ulong value) @safe pure nothrow @nogc
	{
		import core.bitop : rol;

		return (rol(seed, 5) ^ value) * 0x9E3779B97F4A7C15;
	}
}

/// Names of two copies matched so far, where each name stands for exactly one name of the other copy.
struct Renaming
{
	/// Bidirectional mapping used to verify consistent identifier renaming.
	string[string] forward, backward;

	/// Matches `first[i]` with `second[i]`; false when that makes a name stand for two names.
	bool extend(const string[] first, const string[] second) @safe pure
	{
		if (first.length != second.length)
		{
			return false;
		}

		foreach (index, name; first)
		{
			const other = second[index];

			if (forward.require(name, other) != other || backward.require(other, name) != name)
			{
				return false;
			}
		}

		return true;
	}
}

/// How many earlier copies are tried as the twin of a copy before giving up on it.
private enum maxTwinAttempts = 64;

/// Finds the pairs of copies among the fingerprints of `modules` that `cloneScope` asks for.
Clone[] findClones(const ModuleFingerprints[] modules, CloneScope cloneScope)
{
	import std.algorithm : sort;

	import std.array : Appender;

	Appender!(CloneSite[])[ulong] groups;

	void groupFingerprints(size_t moduleIndex, const ModuleFingerprints module_)
	{
		foreach (fingerprint; module_.fingerprints)
		{
			groups.require(fingerprint.hash).put(CloneSite(moduleIndex, fingerprint));
		}
	}

	foreach (moduleIndex, module_; modules)
	{
		groupFingerprints(moduleIndex, module_);
	}

	import std.array : appender;

	auto clones = appender!(Clone[])();

	foreach (group; groups.byValue)
	{
		group.data.sort!(CloneChain.isBefore);
		clones.put(TwinSearch.twinsIn(modules, group.data, cloneScope));
	}

	clones.data.sort!((a, b) => CloneChain.isBefore(a.sites[0], b.sites[0])
		|| (!CloneChain.isBefore(b.sites[0], a.sites[0])
		&& CloneChain.isBefore(a.sites[1], b.sites[1])));
	return CloneChain.mergeOverlapping(clones.data, modules);
}

private struct TwinSearch
{
	/// Pairs each copy in `group`, which is sorted by position, with the nearest earlier copy that is its twin.
	static Clone[] twinsIn(const ModuleFingerprints[] modules, const CloneSite[] group, CloneScope cloneScope)
	{
		Clone[] clones;
		size_t ownModuleStart;

		clones.reserve(group.length);

		foreach (index, later; group)
		{
			if (group[ownModuleStart].moduleIndex != later.moduleIndex)
			{
				ownModuleStart = index;
			}

			const candidates = cloneScope == CloneScope.withinModules ? group[ownModuleStart .. index]
				: group[0 .. ownModuleStart];
			const tried = candidates.length > maxTwinAttempts ? candidates[$ - maxTwinAttempts .. $] : candidates;

			auto match = nearestTwin(modules, tried, later);

			if (match !is null)
			{
				clones ~= Clone([*match, later]);
			}
		}

		return clones;
	}

	static const(CloneSite)* nearestTwin(const ModuleFingerprints[] modules, const CloneSite[] candidates,
		const CloneSite later)
	{
		foreach_reverse (ref earlier; candidates)
		{
			if (isVerifiedPair(modules, earlier, later))
			{
				return &earlier;
			}
		}

		return null;
	}

	static bool isVerifiedPair(const ModuleFingerprints[] modules, const CloneSite first, const CloneSite second)
	{
		const isSameCode = first.fingerprint.nodeCount == second.fingerprint.nodeCount;
		const isOverlapping = first.moduleIndex == second.moduleIndex
			&& CloneChain.overlaps(first.fingerprint.offsets, second.fingerprint.offsets);
		Renaming renaming;
		return isSameCode && !isOverlapping && literalsOf(modules, first) == literalsOf(modules, second)
			&& renaming.extend(namesOf(modules, first), namesOf(modules, second));
	}

	static const(string)[] literalsOf(const ModuleFingerprints[] modules, const CloneSite site)
	{
		return modules[site.moduleIndex].literals[site.fingerprint.literals[0] .. site.fingerprint.literals[1]];
	}

	static const(string)[] namesOf(const ModuleFingerprints[] modules, const CloneSite site)
	{
		return modules[site.moduleIndex].names[site.fingerprint.names[0] .. site.fingerprint.names[1]];
	}
}

/// A clone that grows while the clones continuing it are merged into it.
private struct MergedClone
{
	Clone clone;
	Renaming renaming;
}

/// Merged clones with the same modules and the same distance between their copies continue each other.
private struct ChainKey
{
	size_t firstModule, secondModule;
	long shift;
}

private struct CloneChain
{
	/// Joins the clones that continue each other, such as overlapping statement windows
	static Clone[] mergeOverlapping(Clone[] clones, const ModuleFingerprints[] modules)
	{
		import std.algorithm : map;
		import std.array : array;

		MergedClone[] merged;
		size_t[ChainKey] latest;

		merged.reserve(clones.length);

		foreach (clone; clones)
		{
			const key = ChainKey(clone.sites[0].moduleIndex, clone.sites[1].moduleIndex,
				nodeShift(clone.sites[0], clone.sites[1]));
			const chain = key in latest;

			if (chain !is null && tryExtend(merged[*chain], clone, modules))
			{
				continue;
			}

			Renaming renaming;
			renaming.extend(TwinSearch.namesOf(modules, clone.sites[0]), TwinSearch.namesOf(modules, clone.sites[1]));
			latest[key] = merged.length;
			merged ~= MergedClone(clone, renaming);
		}

		auto result = new Clone[merged.length];

		foreach (index, entry; merged)
		{
			result[index] = entry.clone;
		}

		return result;
	}

	static bool tryExtend(ref MergedClone known, const Clone piece, const ModuleFingerprints[] modules)
	{
		const sites = known.clone.sites;
		const extension = piece.sites;

		if (!isAdjacent(sites[0], extension[0]) || !isAdjacent(sites[1], extension[1]))
		{
			return false;
		}

		const names = unseenParts(sites[0].fingerprint.names[1], extension[0].fingerprint.names,
			extension[1].fingerprint.names);
		const literals = unseenParts(sites[0].fingerprint.literals[1], extension[0].fingerprint.literals,
			extension[1].fingerprint.literals);
		const first = modules[extension[0].moduleIndex];
		const second = modules[extension[1].moduleIndex];
		const isSameCode = first.literals[literals[0][0] .. literals[0][1]] == second.literals[literals[1][0]
			.. literals[1][1]]
			&& known.renaming.extend(first.names[names[0][0] .. names[0][1]], second.names[names[1][0] .. names[1][1]]);

		if (!isSameCode)
		{
			return false;
		}

		known.clone = Clone([spanning(sites[0], extension[0]), spanning(sites[1], extension[1])]);
		return true;
	}

	/// What `piece` adds to the `[begin, end)` ranges of `first` and `second` when `first` is known up to `knownEnd`.
	static size_t[2][2] unseenParts(size_t knownEnd, const size_t[2] first, const size_t[2] second)
	{
		import std.algorithm : max, min;

		const begin = max(knownEnd, first[0]);
		const skipped = begin - first[0];
		return [[begin, max(begin, first[1])], [min(second[0] + skipped, second[1]), second[1]]];
	}

	static CloneSite spanning(const CloneSite first, const CloneSite second)
	{
		return CloneSite(first.moduleIndex, first.fingerprint.spanning(second.fingerprint));
	}

	static bool isAdjacent(const CloneSite first, const CloneSite second)
	{
		const left = first.fingerprint;
		const right = second.fingerprint;
		return first.moduleIndex == second.moduleIndex && left.container != size_t.max
			&& left.container == right.container && right.nodeStart <= left.nodeEnd && left.nodeStart <= right.nodeEnd;
	}

	static long nodeShift(const CloneSite first, const CloneSite second)
	{
		return cast(long) second.fingerprint.nodeStart - cast(long) first.fingerprint.nodeStart;
	}

	static bool isBefore(const CloneSite first, const CloneSite second)
	{
		return first.moduleIndex != second.moduleIndex
			? first.moduleIndex < second.moduleIndex
			: first.fingerprint.offsets[0] < second.fingerprint.offsets[0];
	}

	static bool overlaps(const size_t[2] first, const size_t[2] second) @safe pure nothrow @nogc
	{
		return first[0] < second[1] && second[0] < first[1];
	}
}

/// Where a copy was found and where its twin is.
struct CloneWarning
{
	/// Index of the module receiving the warning.
	size_t moduleIndex;

	/// Byte range of the reported fragment.
	size_t[2] offsets;

	/// Index of the module containing the matching fragment.
	size_t twinModuleIndex;

	/// Starting byte of the matching fragment.
	size_t twinOffset;

	/// Collects the source ranges already reported for these clones.
	static size_t[2][] warningOffsets(CloneWarning[] warnings)
	{
		auto reportedRanges = new size_t[2][warnings.length];

		foreach (index, warning; warnings)
		{
			reportedRanges[index] = warning.offsets;
		}

		return reportedRanges;
	}
}

/// Disjoint byte ranges of one file.
private struct RangeSet
{
	size_t[2][] ranges;

	private size_t firstEndingAfter(size_t offset) const
	{
		size_t low, high = ranges.length;

		while (low < high)
		{
			const middle = (low + high) / 2;

			if (ranges[middle][1] <= offset)
			{
				low = middle + 1;
			}
			else
				high = middle;
		}

		return low;
	}

	bool overlapsAny(const size_t[2] range) const
	{
		const index = firstEndingAfter(range[0]);
		return index < ranges.length && ranges[index][0] < range[1];
	}

	void insertAll(const size_t[2][] ranges)
	{
		foreach (range; ranges)
		{
			insert(range);
		}
	}

	void insert(size_t[2] range)
	{
		import std.array : insertInPlace;

		ranges.insertInPlace(firstEndingAfter(range[0]), range);
	}
}

/// One warning for each copy, from the biggest clones down, leaving out copies that overlap a reported one.
CloneWarning[] warningsFor(const Clone[] clones, const size_t[2][][] alreadyWarned = null)
{
	import std.algorithm : SwapStrategy, sort;

	RangeSet[size_t] reported;

	foreach (moduleIndex, ranges; alreadyWarned)
	{
		reported.require(moduleIndex).insertAll(ranges);
	}

	auto bySize = clones.dup;
	bySize.sort!((a, b) => a.sites[0].fingerprint.nodeCount > b.sites[0].fingerprint.nodeCount, SwapStrategy.stable);

	CloneWarning[] warnings;

	void reportSite(const CloneSite site, const CloneSite twin)
	{
		auto siteRanges = &reported.require(site.moduleIndex);

		if (siteRanges.overlapsAny(site.fingerprint.offsets))
		{
			return;
		}

		siteRanges.insert(site.fingerprint.offsets);
		warnings ~= CloneWarning(site.moduleIndex, site.fingerprint.offsets, twin.moduleIndex,
			twin.fingerprint.offsets[0]);
	}

	foreach (clone; bySize)
	{
		reportSite(clone.sites[0], clone.sites[1]);
		reportSite(clone.sites[1], clone.sites[0]);
	}

	return warnings;
}

/// Offsets where each line of `source` starts.
size_t[] lineStartsOf(const(char)[] source)
{
	import std.array : appender;

	auto starts = appender!(size_t[])([0]);

	foreach (index; 0 .. source.length)
	{
		const isCarriageReturnOfPair = source[index] == '\r' && index + 1 < source.length && source[index + 1] == '\n';

		if (endsLineBreak(source, index) && !isCarriageReturnOfPair)
		{
			starts.put(index + 1);
		}
	}

	return starts.data;
}

/// Diagnostic identifier for matching code fragments.
enum string KEY = "dscanner.style.duplicate_code";

/// Configuration key used to enable clone detection.
enum string CHECK_NAME = "duplicate_code_check";

/// One message for each place that `clones` reports, in the order of `modules`.
Message[] cloneMessages(const ModuleFingerprints[] modules, const CloneWarning[] warnings)
{
	import std.format : format;

	Message[] messages;
	messages.reserve(warnings.length);

	foreach (warning; warnings)
	{
		const source = modules[warning.moduleIndex];
		const start = positionIn(source.lineStarts, warning.offsets[0]);
		const end = positionIn(source.lineStarts, warning.offsets[1]);
		import dscanner.analysis.source_range : SourcePositions;

		const positions = SourcePositions([start[0], end[0]], [start[1], end[1]]);
		const twin = modules[warning.twinModuleIndex];
		const twinPosition = positionIn(twin.lineStarts, warning.twinOffset);
		const text = format!"Code duplicated at %s(%s:%s); extract a shared function."(twin.fileName,
			twinPosition[0], twinPosition[1]);
		const diagnostic = Message.Diagnostic.from(source.fileName, warning.offsets, positions, text);
		messages ~= Message(diagnostic, KEY, CHECK_NAME);
	}

	return messages;
}

/// 1-based line and byte column of `offset`.
size_t[2] positionIn(const size_t[] lineStarts, size_t offset) @safe pure
{
	import std.range : assumeSorted;

	const line = lineStarts.assumeSorted.lowerBound(offset + 1).length;
	return [line, offset - lineStarts[line - 1] + 1];
}

/// Gathers the fingerprints of every analysed module and reports the copies that span modules
final class CloneCollector
{
	/// Per-file fingerprints retained for cross-module matching.
	ModuleFingerprints[] modules;

	/// Previously reported ranges grouped by module.
	size_t[2][][] warned;

	/// Paths already registered with the collector.
	bool[string] fileNames;

	/// Whether the module in `fileName` was added already, such as when a file is analysed twice.
	bool has(string fileName) const
	{
		return (fileName in fileNames) !is null;
	}

	/// Remembers `module_` and the byte ranges that already got a warning, so they get no second one.
	void add(ModuleFingerprints module_, size_t[2][] warnedRanges)
	{
		fileNames[module_.fileName] = true;
		modules ~= module_;
		warned ~= warnedRanges;
	}

	private static Message[] messagesInFile(Message[] messages, string fileName)
	{
		import std.array : appender;

		auto own = appender!(Message[])();

		foreach (message; messages)
		{
			if (message.fileName == fileName)
			{
				own.put(message);
			}
		}

		return own.data;
	}

	/// One set of messages for each module that holds a copy of code from another module.
	MessageSet[] messageSets()
	{
		import std.algorithm : filter;

		auto messages = cloneMessages(modules, warningsFor(findClones(modules, CloneScope.acrossModules), warned));
		MessageSet[] sets;

		sets.reserve(modules.length);

		foreach (module_; modules)
		{
			auto ownMessages = messagesInFile(messages, module_.fileName);

			if (!ownMessages.length)
			{
				continue;
			}

			auto set = new MessageSet;

			set.insert(ownMessages);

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

/// Extends `end` through trailing `.member`, `!arg`, `(args)` and `[index]` tokens.
private size_t postfixEnd(const(char)[] source, size_t initialEnd)
{
	auto end = initialEnd;

	while (source[end - 1] != '}')
	{
		const next = tokenAt(source, end);
		const argument = tokenAfter(source, next.start);

		if (source[end - 1] == '.')
		{
			end = next.end;
		}
		else if (next.value == TOK.dot)
		{
			end = argument.end;
		}
		else if (next.value == TOK.not)
		{
			end = argument.value == TOK.leftParenthesis ? balancedEnd(source, argument.start,
				argument.start) : argument.end;
		}
		else if (next.value == TOK.leftParenthesis || next.value == TOK.leftBracket)
		{
			end = balancedEnd(source, next.start, next.start);
		}
		else
			break;
	}

	return end;
}

/// Reports blocks of code that appear more than once, even when the copies use different names
extern (C++) final class DuplicateCodeCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"duplicate_code_check";

	FingerprintBuilder builder;
	const(void)*[] enteredNodes;
	int bodyDepth;

	CloneCollector cloneCollector;

	extern (D) this(string fileName, TestCode testCode, int minCloneNodes, CloneLiterals literals,
		CloneCollector cloneCollector = null)
	{
		super(fileName, testCode);
		this.cloneCollector = cloneCollector;
		builder.minNodes = minCloneNodes;
		builder.ignoreLiterals = literals == CloneLiterals.ignore;
		fingerprint = NodeFingerprint(this);
		builder.statementEnd = &fingerprint.statementEnd;
	}

	static foreach (Node; FingerprintedNodes!AST)
		override void visit(Node node)
		{
			const isRepeatedVisit = enteredNodes.length && enteredNodes[$ - 1] is cast(const(void)*) node;

			if (bodyDepth == 0 || isRepeatedVisit)
			{
				return super.visit(node);
			}

			enteredNodes ~= cast(const(void)*) node;
			fingerprint.describe(node);
			super.visit(node);
			builder.leave();
			enteredNodes.length--;
		}

	override void visitVarDecl(AST.VarDeclaration declaration)
	{
		if (bodyDepth == 0)
		{
			return super.visitVarDecl(declaration);
		}

		builder.enter(FingerprintedNodes!AST.length, FingerprintBuilder.Role.expression, declaration.loc.fileOffset);
		builder.flag(declaration.storage_class);
		builder.name(declaration.ident.toString().idup);
		super.visitVarDecl(declaration);
		builder.leave();
	}

	override void visit(AST.FuncLiteralDeclaration literal)
	{
		auto returned = literal.fbody ? literal.fbody.isReturnStatement() : null;
		const isExpressionLambda = returned !is null && returned.exp !is null;
		bodyDepth++;

		if (isExpressionLambda)
		{
			fingerprint.describe(returned, FingerprintBuilder.Role.expressionBody);
		}

		super.visit(literal);

		if (isExpressionLambda)
		{
			builder.leave();
		}

		bodyDepth--;
	}

	override void visit(AST.TemplateInstance instance)
	{
		if (bodyDepth > 0)
		{
			builder.name(instance.name.toString().idup);
		}

		super.visit(instance);
	}

	override void visit(AST.Parameter parameter)
	{
		if (bodyDepth == 0)
		{
			return super.visit(parameter);
		}

		builder.enter(FingerprintedNodes!AST.length + 1, FingerprintBuilder.Role.expression, size_t.max);
		builder.flag(parameter.storageClass);
		builder.flag(parameter.ident !is null);

		if (parameter.ident)
		{
			builder.name(parameter.ident.toString().idup);
		}

		super.visit(parameter);
		builder.leave();
	}

	override void visit(AST.Module module_)
	{
		import std.algorithm : map;
		import std.array : array;

		if (cloneCollector !is null && cloneCollector.has(fileName))
		{
			return;
		}

		super.visit(module_);

		if (builder.fingerprints.length == 0)
		{
			return;
		}

		auto modules = [ModuleFingerprints(fileName, lineStartsOf(source), builder.names, builder.literals,
			builder.fingerprints)];
		auto warnings = warningsFor(findClones(modules, CloneScope.withinModules));

		if (cloneCollector !is null)
		{
			cloneCollector.add(modules[0], CloneWarning.warningOffsets(warnings));
		}

		foreach (message; cloneMessages(modules, warnings))
		{
			_messages.insert(message);
		}
	}

	override void visitFuncBody(AST.FuncDeclaration func)
	{
		bodyDepth++;
		super.visitFuncBody(func);
		bodyDepth--;
	}

	NodeFingerprint fingerprint;

	private extern (D) static struct NodeFingerprint
	{
		DuplicateCodeCheck analyzer;

		void nameLoopVariable(AST.Parameter parameter)
		{
			analyzer.builder.flag(parameter.storageClass);
			analyzer.builder.name(parameter.ident.toString().idup);
		}

		void describe(Node)(Node node, FingerprintBuilder.Role role =
			is(Node == AST.CompoundStatement) ? FingerprintBuilder.Role.statementList :
			is(Node : AST.Statement) ? FingerprintBuilder.Role.statement : FingerprintBuilder.Role.expression)
		{
			import std.format : format;
			import std.meta : staticIndexOf;

			size_t offset = size_t.max;

			static if (__traits(hasMember, Node, "loc"))
				if (node.loc.isValid)
				{
					offset = node.loc.fileOffset;
				}

			analyzer.builder.enter(staticIndexOf!(Node, FingerprintedNodes!AST), role, offset);

			static if (__traits(hasMember, Node, "op"))
				analyzer.builder.flag(node.op);

			static if (is(Node : AST.Type))
			{
				analyzer.builder.flag(node.ty);
				analyzer.builder.flag(node.mod);
			}

			static if (is(Node == AST.ScopeGuardStatement))
				analyzer.builder.flag(node.tok);

			static if (is(Node == AST.TypeSArray))
				node.dim.accept(analyzer);

			static if (is(Node == AST.RealExp))
				analyzer.builder.literal(format!"%a"(node.value));
			else static if (is(Node == AST.IntegerExp) || is(Node == AST.StringExp))
				analyzer.builder.literal(node.toString().idup);

			static if (is(Node == AST.ForeachStatement))
			{
				foreach (parameter; *node.parameters)
				{
					nameLoopVariable(parameter);
				}
			}
			else static if (is(Node == AST.ForeachRangeStatement))
				nameLoopVariable(node.param);

			static if (is(Node == AST.IdentifierExp) || is(Node == AST.DotIdExp) || is(Node == AST.TypeIdentifier))
				analyzer.builder.name(node.ident.toString().idup);
		}

		size_t statementEnd(size_t start, size_t lastOffset, FingerprintBuilder.Role role)
		{
			const end = postfixEnd(analyzer.source, balancedEnd(analyzer.source, start, lastOffset));
			const next = tokenAt(analyzer.source, end);
			return role != FingerprintBuilder.Role.expressionBody && next.value == TOK.semicolon ? next.end : end;
		}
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

	private StaticAnalysisConfig smallClones(int minCloneNodes = 10, CloneLiterals literals = CloneLiterals.compare)
	{
		StaticAnalysisConfig config = disabledConfig();
		config.duplicate_code_check = Check.enabled;
		config.min_clone_nodes = minCloneNodes;
		config.clone_ignore_literals = literals == CloneLiterals.ignore;
		return config;
	}

	private Message[] cloneMessagesOf(string code, TestCode testCode, const StaticAnalysisConfig settings)
	{
		import dmd.astcodegen : ASTCodegen;
		import dscanner.analysis.rundmd : parseDmdModule;
		import dscanner.analysis.helpers : makeScratchDir;
		import std.file : rmdirRecurse, write;
		import std.path : buildPath;

		const scratchDir = makeScratchDir("clones");
		scope (exit)
			rmdirRecurse(scratchDir);

		const fileName = buildPath(scratchDir, "test.d");
		write(fileName, code);
		auto check = new DuplicateCodeCheck!ASTCodegen(fileName, testCode, settings.min_clone_nodes,
			settings.clone_ignore_literals ? CloneLiterals.ignore : CloneLiterals.compare);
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

	private string[] warnedTexts(string code, const StaticAnalysisConfig settings)
	{
		import std.algorithm : map, sort;
		import std.array : array;

		auto messages = cloneMessagesOf(code, TestCode.analyse, settings);
		messages.sort!((a, b) => a.diagnostic.startIndex < b.diagnostic.startIndex);
		auto texts = new string[messages.length];

		foreach (index, message; messages)
		{
			texts[index] = code[message.diagnostic.startIndex .. message.diagnostic.endIndex];
		}

		return texts;
	}

	private void assertWarned(string code, int minCloneNodes, string[] expected,
		CloneLiterals literals = CloneLiterals.compare, string file = __FILE__, size_t line = __LINE__)
	{
		import core.exception : AssertError;
		import std.conv : to;

		const actual = warnedTexts(code, smallClones(minCloneNodes, literals));

		enforce(actual == expected,
			new AssertError("expected " ~ expected.to!string ~ " but got " ~ actual.to!string, file, line));
	}
}

unittest
{
	assert(cloneMessagesOf(twoIdenticalUnittests, TestCode.skip, smallClones()).length == 0);
}

unittest
{
	assert(cloneMessagesOf(twoIdenticalUnittests, TestCode.analyse, smallClones()).length == 2);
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
	}c, smallClones(10, CloneLiterals.ignore));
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

	private Message[] everyMessage(const string[2][] files, int minCloneNodes)
	{
		import dmd.astcodegen : ASTCodegen;
		import dscanner.analysis.rundmd : analyzeDmd, parseDmdModule;
		import dscanner.utils : getModuleName;
		import std.array : array;
		import dscanner.analysis.helpers : makeScratchDir;
		import std.file : rmdirRecurse, write;
		import std.path : buildPath;

		const scratchDir = makeScratchDir("clones");
		scope (exit)
			rmdirRecurse(scratchDir);

		import std.array : appender;

		auto collector = new CloneCollector;
		auto messages = appender!(Message[])();

		foreach (file; files)
		{
			const fileName = buildPath(scratchDir, file[0]);
			write(fileName, file[1]);
			auto parsed = parseDmdModule(fileName, file[1]);
			messages.put(analyzeDmd(fileName, parsed, getModuleName(parsed.md), smallClones(minCloneNodes),
				collector)[]);
		}

		foreach (set; collector.messageSets)
		{
			messages.put(set[]);
		}

		return messages.data;
	}

	private MessageSet[] crossModuleSets(string[] moduleSources)
	{
		import dmd.astcodegen : ASTCodegen;
		import dscanner.analysis.rundmd : analyzeDmd, parseDmdModule;
		import dscanner.utils : getModuleName;
		import std.conv : to;
		import dscanner.analysis.helpers : makeScratchDir;
		import std.file : rmdirRecurse, write;
		import std.path : buildPath;

		const scratchDir = makeScratchDir("clones");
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

unittest
{
	const code = q{int f(S a){before(1); return a.b.c;} int g(S t){before(2); return t.d.e;}};
	assertWarned(code, 3, ["return a.b.c;", "return t.d.e;"]);
}

unittest
{
	const code = q{int f(S a){before(1); return foo!(int, 2);} int g(S t){before(2); return bar!(int, 2);}};
	assertWarned(code, 3, ["return foo!(int, 2);", "return bar!(int, 2);"]);
}

unittest
{
	const code = q{int f(S a){before(1); return x.y!"z";} int g(S t){before(2); return p.q!"z";}};
	assertWarned(code, 3, ["return x.y!\"z\";", "return p.q!\"z\";"]);
}

unittest
{
	const code = q{int f(S a){before(1); return a.b!int.c;} int g(S t){before(2); return t.d!int.c;}};
	assertWarned(code, 3, ["return a.b!int.c;", "return t.d!int.c;"]);
}

unittest
{
	const code = q{int f(S a){before(1); return a[i];} int g(S t){before(2); return t[i];}};
	assertWarned(code, 3, ["return a[i];", "return t[i];"]);
}

unittest
{
	const code = q{int f(S a){before(1); return a[1 .. 2];} int g(S t){before(2); return t[1 .. 2];}};
	assertWarned(code, 3, ["return a[1 .. 2];", "return t[1 .. 2];"]);
}

unittest
{
	const code = q{int f(S a){before(1); return foo!int(x);} int g(S t){before(2); return bar!int(x);}};
	assertWarned(code, 3, ["return foo!int(x);", "return bar!int(x);"]);
}

unittest
{
	const code = q{int f(S a){before(1); return a.b!int;} int g(S t){before(2); return t.d!int;}};
	assertWarned(code, 3, ["return a.b!int;", "return t.d!int;"]);
}

unittest
{
	assertWarned(q{int f(){return 29517;} int g(){return 87960;}}, 3, []);
}

unittest
{
	assertWarned(q{double f(){return 1.0000000000000002;} double g(){return 1.0000000000000004;}}, 3, []);
}

unittest
{
	assertWarned(q{int f(){return 29517;} int g(){return 29517;}}, 3, ["{return 29517;}", "{return 29517;}"]);
}

unittest
{
	assertWarned(q{void f(){int x=1,y=2; use(x);} void g(){int a=1,b=2; use(b);}}, 12, []);
}

unittest
{
	assertWarned(q{void f(){int x=1,y=2; use(x);} void g(){int a=1,b=2; use(a);}}, 12,
		["{int x=1,y=2; use(x);}", "{int a=1,b=2; use(a);}"]);
}

unittest
{
	assertWarned(q{void f(){foreach (v; a) use(v);} void g(){foreach (w; a) use(outer);}}, 6, []);
}

unittest
{
	assertWarned(q{void f(){foreach (v; a) use(v);} void g(){foreach (w; a) use(w);}}, 6,
		["{foreach (v; a) use(v);}", "{foreach (w; a) use(w);}"]);
}

unittest
{
	assertWarned(q{void f(){foo!int(1); foo!int(2);} void g(){bar!int(1); baz!int(2);}}, 8, []);
}

unittest
{
	assertWarned(q{void f(){foo!int(1); foo!int(2);} void g(){bar!int(1); bar!int(2);}}, 8,
		["{foo!int(1); foo!int(2);}", "{bar!int(1); bar!int(2);}"]);
}

unittest
{
	assertWarned(q{void f(){scope(exit) cleanup();} void g(){scope(failure) cleanup();}}, 5, []);
}

unittest
{
	assertWarned(q{void f(){scope(exit) cleanup();} void g(){scope(exit) tidy();}}, 5,
		["{scope(exit) cleanup();}", "{scope(exit) tidy();}"]);
}

unittest
{
	assertWarned(q{void f(){int[2] a; use(a);} void g(){int[3] b; use(b);}}, 8, []);
}

unittest
{
	assertWarned(q{void f(){int[2] a; use(a);} void g(){int[2] b; use(b);}}, 8,
		["{int[2] a; use(a);}", "{int[2] b; use(b);}"]);
}

unittest
{
	assertWarned(q{void f(){const(int)[] a; use(a);} void g(){immutable(int)[] b; use(b);}}, 8, []);
}

unittest
{
	assertWarned(q{auto f=(int x)=>x*x+x; auto g=(int y)=>y*y+y;}, 3, ["x*x+x", "y*y+y"]);
}

unittest
{
	assertWarned(q{auto f=(int x)=>x*x+x; auto g=(int y)=>y*x+y;}, 3, []);
}

unittest
{
	assertWarned(q{int f(int x){return x+1;} enum unrelated=79; int g(int x){return x*2;}
		int h(int a){return a+1;} struct Between{string[] names;} int k(int a){return a*2;}}, 5,
		["{return x+1;}", "{return x*2;}", "{return a+1;}", "{return a*2;}"]);
}

unittest
{
	enum string copy = q{int f(int x){return x+1;}};
	enum string twoCopies = q{int f(int x){return x+1;} int g(int y){return y+1;}};
	assert(everyMessage([["a.d", twoCopies], ["b.d", copy]], 5).length == 3);
}

unittest
{
	enum string twoCopies = q{int f(int x){return x+1;} int g(int y){return y+1;}};
	assert(everyMessage([["a.d", twoCopies], ["a.d", twoCopies]], 5).length == 2);
}

unittest
{
	enum string code = q{void prefix() { f(11); f(22); }
		void suffix() { f(22); f(33); }
		void left()   { f(1); f(11); f(22); f(33); f(2); }
		void right()  { f(3); f(11); f(22); f(33); f(4); }};
	assertWarned(code, 8, ["f(11); f(22);", "f(22); f(33);", "f(11); f(22); f(33);", "f(11); f(22); f(33);"]);
}

unittest
{
	import std.array : replicate;

	const code = "void f(int x){" ~ "consume(x+1);".replicate(40) ~ "}";
	assert(warnedTexts(code, smallClones(10)).length <= 2);
}
