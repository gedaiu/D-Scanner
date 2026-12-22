module dscanner.analysis.duplicate_code;

import std.exception : enforce;
import dscanner.analysis.base;
import dscanner.analysis.source_range : balancedEnd, endsLineBreak, tokenAfter, tokenAt;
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

	/// Range `[begin, end)` of the module's `literals` that appear in the code.
	size_t[2] literals;

	/// `nodeStart` of the statement list that holds the code, or `size_t.max` outside of one.
	size_t container = size_t.max;
}

/// Everything the clone search needs to know about one module, without keeping its AST.
struct ModuleFingerprints
{
	string fileName;
	size_t[] lineStarts;
	string[] names;
	string[] literals;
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
		expressionBody,
	}

	size_t minNodes;
	bool ignoreLiterals;
	size_t delegate(size_t start, size_t lastOffset, bool takesSemicolon) statementEnd;

	string[] names;
	string[] literals;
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
			return Fingerprint(mix(hash, childCount), builder.nodeCounter - nodeStart, nodeStart, [start, start],
				[namesBegin, builder.names.length], [literalsBegin, builder.literals.length], container);
		}

		void addChild(Child child)
		{
			import std.algorithm : max;

			hash = mix(hash, child.fingerprint.hash);
			childCount++;
			lastOffset = max(lastOffset, child.lastOffset);

			if (role == Role.statementList)
			{
				children ~= child;
			}
		}
	}

	private Frame[] frames;
	private size_t nodeCounter;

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
		frames[$ - 1].hash = mix(frames[$ - 1].hash, value);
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

	void name(string identifier)
	{
		names ~= identifier;
	}

	void leave()
	{
		auto frame = frames[$ - 1];
		frames.length--;

		auto finished = frame.fingerprint(this);

		if (frame.role == Role.statementList)
		{
			addWindows(frame.children, frame.nodeStart);
		}

		if (frame.role != Role.expression && frame.start != size_t.max && finished.nodeCount >= minNodes)
		{
			finished.offsets[1] = statementEnd(frame.start, frame.lastOffset, frame.role != Role.expressionBody);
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
			{
				continue;
			}

			const begin = statements[first];
			const end = statements[last];
			fingerprints ~= Fingerprint(hash, nodeCount, begin.fingerprint.nodeStart,
				[begin.start, statementEnd(end.start, end.lastOffset, true)],
				[begin.fingerprint.names[0], end.fingerprint.names[1]],
				[begin.fingerprint.literals[0], end.fingerprint.literals[1]], container);
		}
	}
}

/// Names of two copies matched so far, where each name stands for exactly one name of the other copy.
struct Renaming
{
	private string[string] forward, backward;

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

	CloneSite[][ulong] groups;

	foreach (moduleIndex, module_; modules)
	{
		foreach (fingerprint; module_.fingerprints)
		{
			groups[fingerprint.hash] ~= CloneSite(moduleIndex, fingerprint);
		}
	}

	Clone[] clones;

	foreach (group; groups.byValue)
	{
		group.sort!isBefore;
		clones ~= twinsIn(modules, group, cloneScope);
	}

	clones.sort!((a, b) => isBefore(a.sites[0], b.sites[0]) || (!isBefore(b.sites[0], a.sites[0])
		&& isBefore(a.sites[1], b.sites[1])));
	return mergeOverlapping(clones, modules);
}

/// Pairs each copy in `group`, which is sorted by position, with the nearest earlier copy that is its twin.
private Clone[] twinsIn(const ModuleFingerprints[] modules, const CloneSite[] group, CloneScope cloneScope)
{
	Clone[] clones;
	size_t ownModuleStart;

	foreach (index, later; group)
	{
		if (group[ownModuleStart].moduleIndex != later.moduleIndex)
		{
			ownModuleStart = index;
		}

		const candidates = cloneScope == CloneScope.withinModules ? group[ownModuleStart .. index]
			: group[0 .. ownModuleStart];
		const tried = candidates.length > maxTwinAttempts ? candidates[$ - maxTwinAttempts .. $] : candidates;

		foreach_reverse (earlier; tried)
		{
			if (!isVerifiedPair(modules, earlier, later))
			{
				continue;
			}

			clones ~= Clone([earlier, later]);
			break;
		}
	}

	return clones;
}

private bool isVerifiedPair(const ModuleFingerprints[] modules, const CloneSite first, const CloneSite second)
{
	const isSameCode = first.fingerprint.nodeCount == second.fingerprint.nodeCount;
	const isOverlapping = first.moduleIndex == second.moduleIndex
		&& overlaps(first.fingerprint.offsets, second.fingerprint.offsets);
	Renaming renaming;
	return isSameCode && !isOverlapping && literalsOf(modules, first) == literalsOf(modules, second)
		&& renaming.extend(namesOf(modules, first), namesOf(modules, second));
}

private const(string)[] literalsOf(const ModuleFingerprints[] modules, const CloneSite site)
{
	return modules[site.moduleIndex].literals[site.fingerprint.literals[0] .. site.fingerprint.literals[1]];
}

private const(string)[] namesOf(const ModuleFingerprints[] modules, const CloneSite site)
{
	return modules[site.moduleIndex].names[site.fingerprint.names[0] .. site.fingerprint.names[1]];
}

private bool overlaps(const size_t[2] first, const size_t[2] second) @safe pure nothrow @nogc
{
	return first[0] < second[1] && second[0] < first[1];
}

private bool isBefore(const CloneSite first, const CloneSite second)
{
	return first.moduleIndex != second.moduleIndex
		? first.moduleIndex < second.moduleIndex
		: first.fingerprint.offsets[0] < second.fingerprint.offsets[0];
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

/// Joins the clones that continue each other, such as overlapping statement windows
private Clone[] mergeOverlapping(Clone[] clones, const ModuleFingerprints[] modules)
{
	import std.algorithm : map;
	import std.array : array;

	MergedClone[] merged;
	size_t[ChainKey] latest;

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
		renaming.extend(namesOf(modules, clone.sites[0]), namesOf(modules, clone.sites[1]));
		latest[key] = merged.length;
		merged ~= MergedClone(clone, renaming);
	}

	return merged.map!(entry => entry.clone).array;
}

private bool tryExtend(ref MergedClone known, const Clone piece, const ModuleFingerprints[] modules)
{
	const sites = known.clone.sites;

	if (!isAdjacent(sites[0], piece.sites[0]) || !isAdjacent(sites[1], piece.sites[1]))
	{
		return false;
	}

	const names = unseenParts(sites[0].fingerprint.names[1], piece.sites[0].fingerprint.names,
		piece.sites[1].fingerprint.names);
	const literals = unseenParts(sites[0].fingerprint.literals[1], piece.sites[0].fingerprint.literals,
		piece.sites[1].fingerprint.literals);
	const first = modules[piece.sites[0].moduleIndex];
	const second = modules[piece.sites[1].moduleIndex];
	const isSameCode = first.literals[literals[0][0] .. literals[0][1]] == second.literals[literals[1][0] .. literals[1][1]]
		&& known.renaming.extend(first.names[names[0][0] .. names[0][1]], second.names[names[1][0] .. names[1][1]]);

	if (!isSameCode)
	{
		return false;
	}

	known.clone = Clone([spanning(sites[0], piece.sites[0]), spanning(sites[1], piece.sites[1])]);
	return true;
}

/// What `piece` adds to the `[begin, end)` ranges of `first` and `second` when `first` is known up to `knownEnd`.
private size_t[2][2] unseenParts(size_t knownEnd, const size_t[2] first, const size_t[2] second)
{
	import std.algorithm : max, min;

	const begin = max(knownEnd, first[0]);
	const skipped = begin - first[0];
	return [[begin, max(begin, first[1])], [min(second[0] + skipped, second[1]), second[1]]];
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
		[min(firstPrint.names[0], secondPrint.names[0]), max(firstPrint.names[1], secondPrint.names[1])],
		[min(firstPrint.literals[0], secondPrint.literals[0]), max(firstPrint.literals[1], secondPrint.literals[1])],
		firstPrint.container));
}

private bool isAdjacent(const CloneSite first, const CloneSite second)
{
	const firstEnd = first.fingerprint.nodeStart + first.fingerprint.nodeCount;
	const secondEnd = second.fingerprint.nodeStart + second.fingerprint.nodeCount;
	return first.moduleIndex == second.moduleIndex && first.fingerprint.container != size_t.max
		&& first.fingerprint.container == second.fingerprint.container
		&& second.fingerprint.nodeStart <= firstEnd && first.fingerprint.nodeStart <= secondEnd;
}

private long nodeShift(const CloneSite first, const CloneSite second)
{
	return cast(long) second.fingerprint.nodeStart - cast(long) first.fingerprint.nodeStart;
}

/// Where a copy was found and where its twin is.
struct CloneWarning
{
	size_t moduleIndex;
	size_t[2] offsets;
	size_t twinModuleIndex;
	size_t twinOffset;
}

/// Disjoint byte ranges of one file.
private struct RangeSet
{
	private size_t[2][] ranges;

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
		foreach (range; ranges)
		{
			reported.require(moduleIndex).insert(range);
	}
		}

	auto bySize = clones.dup;
	bySize.sort!((a, b) => a.sites[0].fingerprint.nodeCount > b.sites[0].fingerprint.nodeCount, SwapStrategy.stable);

	CloneWarning[] warnings;

	foreach (clone; bySize)
	{
		foreach (side; 0 .. 2)
		{
			const site = clone.sites[side];
			const twin = clone.sites[1 - side];
			auto siteRanges = &reported.require(site.moduleIndex);

			if (siteRanges.overlapsAny(site.fingerprint.offsets))
			{
				continue;
			}

			siteRanges.insert(site.fingerprint.offsets);
			warnings ~= CloneWarning(site.moduleIndex, site.fingerprint.offsets, twin.moduleIndex,
				twin.fingerprint.offsets[0]);
		}
	}

	return warnings;
}

/// Offsets where each line of `source` starts.
size_t[] lineStartsOf(const(char)[] source)
{
	size_t[] starts = [0];

	foreach (index; 0 .. source.length)
	{
		const isCarriageReturnOfPair = source[index] == '\r' && index + 1 < source.length && source[index + 1] == '\n';

		if (endsLineBreak(source, index) && !isCarriageReturnOfPair)
		{
			starts ~= index + 1;
		}
	}

	return starts;
}

enum string KEY = "dscanner.style.duplicate_code";
enum string CHECK_NAME = "duplicate_code_check";

/// One message for each place that `clones` reports, in the order of `modules`.
Message[] cloneMessages(const ModuleFingerprints[] modules, const CloneWarning[] warnings)
{
	import std.format : format;

	Message[] messages;

	foreach (warning; warnings)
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

/// 1-based line and byte column of `offset`.
size_t[2] positionIn(const size_t[] lineStarts, size_t offset) @safe pure
{
	import std.range : assumeSorted;

	const line = lineStarts.assumeSorted.lowerBound(offset + 1).length;
	return [line, offset - lineStarts[line - 1] + 1];
}

/// Gathers the fingerprints of every analysed module and reports the copies that span modules
class CloneCollector
{
	private ModuleFingerprints[] modules;
	private size_t[2][][] warned;
	private bool[string] fileNames;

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

	/// One set of messages for each module that holds a copy of code from another module.
	MessageSet[] messageSets()
	{
		import std.algorithm : filter;

		auto messages = cloneMessages(modules, warningsFor(findClones(modules, CloneScope.acrossModules), warned));
		MessageSet[] sets;

		foreach (module_; modules)
		{
			auto ownMessages = messages.filter!(message => message.fileName == module_.fileName);

			if (ownMessages.empty)
			{
				continue;
			}

			auto set = new MessageSet;

			foreach (message; ownMessages)
			{
				set.insert(message);
			}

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
private size_t postfixEnd(const(char)[] source, size_t end)
{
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
			end = argument.value == TOK.leftParenthesis ? balancedEnd(source, argument.start, argument.start) : argument.end;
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

	extern (D) private size_t statementEnd(size_t start, size_t lastOffset, bool takesSemicolon)
	{
		const end = postfixEnd(source, balancedEnd(source, start, lastOffset));
		const next = tokenAt(source, end);
		return takesSemicolon && next.value == TOK.semicolon ? next.end : end;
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
			describe(node);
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
			describe(returned, true);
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

	extern (D) private void nameLoopVariable(AST.Parameter parameter)
	{
		builder.flag(parameter.storageClass);
		builder.name(parameter.ident.toString().idup);
	}

	extern (D) private void describe(Node)(Node node, bool isExpressionBody = false)
	{
		import std.format : format;
		import std.meta : staticIndexOf;

		alias Role = FingerprintBuilder.Role;
		enum staticRole = is(Node == AST.CompoundStatement) ? Role.statementList
			: is(Node : AST.Statement) ? Role.statement : Role.expression;
		const role = isExpressionBody ? Role.expressionBody : staticRole;

		size_t offset = size_t.max;

		static if (__traits(hasMember, Node, "loc"))
			if (node.loc.isValid)
			{
				offset = node.loc.fileOffset;
			}

		builder.enter(staticIndexOf!(Node, FingerprintedNodes!AST), role, offset);

		static if (__traits(hasMember, Node, "op"))
			builder.flag(node.op);

		static if (is(Node : AST.Type))
		{
			builder.flag(node.ty);
			builder.flag(node.mod);
		}

		static if (is(Node == AST.ScopeGuardStatement))
			builder.flag(node.tok);

		static if (is(Node == AST.TypeSArray))
			node.dim.accept(this);

		static if (is(Node == AST.RealExp))
			builder.literal(format!"%a"(node.value));
		else static if (is(Node == AST.IntegerExp) || is(Node == AST.StringExp))
			builder.literal(node.toString().idup);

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
			builder.name(node.ident.toString().idup);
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
			cloneCollector.add(modules[0], warnings.map!(warning => warning.offsets).array);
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

	private Message[] cloneMessagesOf(string code, bool skipTests, int minCloneNodes = 10, bool ignoreLiterals = false)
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
		auto check = new DuplicateCodeCheck!ASTCodegen(fileName, skipTests, minCloneNodes, ignoreLiterals);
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

	private string[] warnedTexts(string code, int minCloneNodes, bool ignoreLiterals = false)
	{
		import std.algorithm : map, sort;
		import std.array : array;

		auto messages = cloneMessagesOf(code, false, minCloneNodes, ignoreLiterals);
		messages.sort!((a, b) => a.diagnostic.startIndex < b.diagnostic.startIndex);
		return messages.map!(message => code[message.diagnostic.startIndex .. message.diagnostic.endIndex]).array;
	}

	private void assertWarned(string code, int minCloneNodes, string[] expected, bool ignoreLiterals = false,
		string file = __FILE__, size_t line = __LINE__)
	{
		import core.exception : AssertError;
		import std.conv : to;

		const actual = warnedTexts(code, minCloneNodes, ignoreLiterals);

		enforce(actual == expected,
			new AssertError("expected " ~ expected.to!string ~ " but got " ~ actual.to!string, file, line));
	}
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

	private Message[] everyMessage(const string[2][] files, int minCloneNodes)
	{
		import dmd.astcodegen : ASTCodegen;
		import dscanner.analysis.rundmd : analyzeDmd, parseDmdModule;
		import dscanner.utils : getModuleName;
		import std.array : array;
		import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
		import std.path : buildPath;
		import std.uuid : randomUUID;

		const scratchDir = buildPath(tempDir, "dscanner-test-" ~ randomUUID().toString());
		mkdirRecurse(scratchDir);
		scope (exit)
			rmdirRecurse(scratchDir);

		auto collector = new CloneCollector;
		Message[] messages;

		foreach (file; files)
		{
			const fileName = buildPath(scratchDir, file[0]);
			write(fileName, file[1]);
			auto parsed = parseDmdModule(fileName, file[1]);
			messages ~= analyzeDmd(fileName, parsed, getModuleName(parsed.md), smallClones(minCloneNodes),
				collector)[].array;
		}

		foreach (set; collector.messageSets)
		{
			messages ~= set[].array;
		}

		return messages;
	}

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
	assert(warnedTexts(code, 10).length <= 2);
}
