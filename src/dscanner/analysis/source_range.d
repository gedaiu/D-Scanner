/// Helpers for finding the source text that dmd AST nodes were parsed from.
///
/// dmd only records where a node starts (and for binary expressions, where
/// the operator is), so warning ranges are recovered by re-lexing the source.
/// Every function taking `source` expects it to be followed by a 0 byte in
/// memory, as string literals and `BaseAnalyzerDmd.source` are.
module dscanner.analysis.source_range;

import dmd.expression : Expression;
import dmd.lexer : Lexer;
import dmd.tokens : TOK, Token;

/// A token and the byte offsets `[start, end)` it occupies in the source.
struct SourceToken
{
	TOK value;
	size_t start, end;
}

/**
 * `[start, end)` of the type written before the declaration name at
 * `nameOffset`, without leading attributes such as `public`, `static` or
 * `@safe`.
 */
size_t[2] typeBeforeName(const(char)[] source, size_t nameOffset)
{
	import std.algorithm : canFind;

	static immutable attributes = [TOK.public_, TOK.private_, TOK.protected_, TOK.package_,
		TOK.export_, TOK.static_, TOK.final_, TOK.override_, TOK.abstract_, TOK.synchronized_,
		TOK.deprecated_, TOK.pure_, TOK.nothrow_, TOK.extern_, TOK.at];

	size_t[2] type = [size_t.max, nameOffset];
	auto tokens = tokensFrom(source, declarationStart(source, nameOffset));

	while (!tokens.empty && tokens.front.start < nameOffset)
	{
		const token = tokens.front;

		if (type[0] == size_t.max && attributes.canFind(token.value))
		{
			tokens.popFront();

			// `@name`, `@name(args)` and `extern(C)`
			if (token.value == TOK.at && !tokens.empty)
			{
				tokens.popFront();
			}

			if (!tokens.empty && tokens.front.value == TOK.leftParenthesis)
			{
				tokens = tokensFrom(source, balancedEnd(source, tokens.front.start, tokens.front.start));
			}

			continue;
		}

		if (type[0] == size_t.max)
		{
			type[0] = token.start;
		}

		type[1] = token.end;
		tokens.popFront();
	}

	return type;
}

/// Lazily lexes `source` starting at `offset`, ending before the end of file.
/// Comments are skipped unless `includeComments` is set, which yields them as `TOK.comment`.
auto tokensFrom(const(char)[] source, size_t offset, bool includeComments = false)
{
	import std.algorithm : startsWith;
	import std.string : indexOf;

	static struct Tokens
	{
		private Lexer lexer;
		private const(char)[] source;
		private SourceToken current;

		bool empty() const
		{
			return current.value == TOK.endOfFile;
		}

		SourceToken front() const
		{
			return current;
		}

		void popFront()
		{
			lexNextFrom(current.end);
		}

		private void lexNextFrom(size_t offset)
		{
			// the lexer is shared by every range over this source, so each one repositions it
			lexer.p = source.ptr + offset;
			lexer.token = Token.init;
			// dmd's location tables only grow while lexing; the shared lexer's are never read
			lexer.baseLoc.lines = lexer.baseLoc.lines[0 .. 1];
			lexer.baseLoc.substitutions = null;
			lexer.nextToken();
			current = SourceToken(lexer.token.value, lexer.token.ptr - source.ptr,
				endOfToken(source, lexer.p - source.ptr));
		}
	}

	auto tokens = Tokens(lexerFor(source, includeComments), source);
	tokens.lexNextFrom(offset == 0 && source.startsWith("#!") ? source.indexOf('\n') + 1 : offset);
	return tokens;
}

/// Creating a lexer reserves a source location range as long as the source in a table that is never
/// freed, so the lexers are kept for the last source instead of one being created per call.
private Lexer lexerFor(const(char)[] source, bool includeComments)
{
	import dmd.errorsink : ErrorSinkNull;

	static Lexer[2] lexers;
	static const(char)* cachedBase;
	static size_t cachedLength;

	if (cachedBase != source.ptr || cachedLength != source.length)
	{
		lexers = [null, null];
		cachedBase = source.ptr;
		cachedLength = source.length;
	}

	if (!lexers[includeComments])
	{
		lexers[includeComments] = new Lexer(null, source.ptr, 0, source.length, false, includeComments,
			new ErrorSinkNull, null);
	}

	return lexers[includeComments];
}

/// dmd leaves a line comment ended by U+2028 or U+2029 pointing at the last byte of the separator
private size_t endOfToken(const(char)[] source, size_t end)
{
	const isInsideSeparator = end >= 2 && (source.ptr[end] == 0xA8 || source.ptr[end] == 0xA9)
		&& source[end - 1] == 0x80 && source[end - 2] == 0xE2;
	return isInsideSeparator ? end - 2 : end;
}

/**
 * Start offset of the declaration whose name is at `nameOffset`: the first
 * token after the preceding `{`, `}`, `;` or `:`, so return types and
 * attributes are included.
 */
size_t declarationStart(const(char)[] source, size_t nameOffset)
{
	import std.string : lastIndexOfAny;

	const separator = source[0 .. nameOffset].lastIndexOfAny("{};:");
	return tokenAt(source, separator + 1).start;
}

/// The token starting at `offset`.
SourceToken tokenAt(const(char)[] source, size_t offset)
{
	return tokensFrom(source, offset).front;
}

/// End offset of the qualified name `a.b.c` starting at `offset`.
size_t qualifiedNameEnd(const(char)[] source, size_t offset)
{
	size_t end = offset;
	bool expectIdentifier = true;

	foreach (token; tokensFrom(source, offset))
	{
		if (token.value != (expectIdentifier ? TOK.identifier : TOK.dot))
		{
			break;
		}

		if (expectIdentifier)
		{
			end = token.end;
		}

		expectIdentifier = !expectIdentifier;
	}

	return end;
}

/// The first identifier spelled `name` at or after `offset`, or a token of
/// kind `TOK.endOfFile` when there is none.
SourceToken findIdentifier(const(char)[] source, size_t offset, const(char)[] name)
{
	return firstToken(source, offset,
		(SourceToken token) => token.value == TOK.identifier && source[token.start .. token.end] == name);
}

private SourceToken firstToken(const(char)[] source, size_t offset, scope bool delegate(SourceToken) matches)
{
	foreach (token; tokensFrom(source, offset))
	{
		if (matches(token))
		{
			return token;
	}
		}

	return SourceToken(TOK.endOfFile, source.length, source.length);
}

/**
 * End offset of the code that starts at `start` and whose last token starts
 * at `lastTokenStart`. Brackets opened in between are followed to their
 * closing token, so `[1, 2, 3]` ends after `]` although dmd only records `3`.
 */
size_t balancedEnd(const(char)[] source, size_t start, size_t lastTokenStart)
{
	size_t depth;

	foreach (token; tokensFrom(source, start))
	{
		if (isOpening(token.value))
		{
			depth++;
		}
		else if (isClosing(token.value) && depth > 0)
		{
			depth--;
		}

		if (token.start >= lastTokenStart && depth == 0)
		{
			return token.end;
		}
	}

	return source.length;
}

private bool isOpening(TOK value)
{
	return value == TOK.leftParenthesis || value == TOK.leftBracket || value == TOK.leftCurly;
}

private bool isClosing(TOK value)
{
	return value == TOK.rightParenthesis || value == TOK.rightBracket || value == TOK.rightCurly;
}

/// `[start, end)` of every `unittest` block, from the keyword to the closing brace.
size_t[2][] unittestExtents(const(char)[] source)
{
	size_t[2][] extents;
	TOK previous;

	foreach (token; tokensFrom(source, 0))
	{
		const isCondition = previous == TOK.leftParenthesis;
		previous = token.value;

		if (token.value != TOK.unittest_ || isCondition)
		{
			continue;
		}

		const opening = findToken(source, token.end, TOK.leftCurly).start;
		extents ~= [token.start, balancedEnd(source, opening, opening)];
	}

	return extents;
}

/// The first token of kind `value` at or after `offset`, or a token of kind
/// `TOK.endOfFile` when there is none.
SourceToken findToken(const(char)[] source, size_t offset, TOK value)
{
	return firstToken(source, offset, (SourceToken token) => token.value == value);
}

/// Whether `offset` lies inside one of `extents`.
bool isWithin(const size_t[2][] extents, size_t offset)
{
	import std.algorithm : any;

	return extents.any!(extent => extent[0] <= offset && offset < extent[1]);
}

/// 1-based lines and byte columns of a `[start, end)` offset pair.
struct SourcePositions
{
	size_t[2] lines, columns;
}

/// ditto
SourcePositions positionsOf(const(char)[] source, size_t[2] offsets)
{
	SourcePositions positions;

	foreach (i, offset; offsets)
	{
		positions.lines[i] = lineBreaksBefore(source, offset) + 1;
		positions.columns[i] = offset - lineStartOf(source, offset) + 1;
	}

	return positions;
}

/// Offset where the line containing `offset` starts. A line ends with `\n`, `\r`, `\r\n`, U+2028 or U+2029.
size_t lineStartOf(const(char)[] source, size_t offset)
{
	foreach_reverse (i; 0 .. offset)
	{
		if (endsLineBreak(source, i))
		{
			return i + 1;
		}
	}

	return 0;
}

/// The whitespace before the first token on the line holding `offset`
const(char)[] indentAt(const(char)[] source, size_t offset)
{
	import std.algorithm.searching : countUntil;

	const lineStart = lineStartOf(source, offset);
	const line = source[lineStart .. offset];
	const indentLength = line.countUntil!(character => character != ' ' && character != '\t');
	return indentLength < 0 ? line : line[0 .. indentLength];
}

/// One indent level: a tab when the owner line is tab indented, otherwise the file's smallest space indent
const(char)[] indentUnit(const(char)[] source, const(char)[] ownerIndent)
{
	import std.algorithm : filter, map, minElement;
	import std.string : lineSplitter, stripLeft;

	if (ownerIndent.length > 0 && ownerIndent[0] == '\t')
	{
		return "\t";
	}

	auto spaceIndents = source.lineSplitter
		.filter!(line => line.length > 0 && line[0] == ' ' && line.stripLeft.length > 0)
		.map!(line => cast(ptrdiff_t) line.length - line.stripLeft.length);
	return spaceIndents.empty ? "\t" : "          "[0 .. spaceIndents.minElement];
}

/// The line break the source uses: `\r\n` when it contains one, otherwise `\n`
string lineEndingOf(const(char)[] source)
{
	import std.algorithm.searching : canFind;

	return source.canFind("\r\n") ? "\r\n" : "\n";
}

/// Offset just past the first `;` after `offset` that is outside any brackets
size_t statementEnd(const(char)[] source, size_t offset)
{
	size_t depth;

	foreach (token; tokensFrom(source, offset))
	{
		if (depth == 0 && token.value == TOK.semicolon)
		{
			return token.end;
		}

		if (isOpening(token.value))
		{
			depth++;
		}

		if (isClosing(token.value) && depth == 0)
		{
			return token.start;
		}

		if (isClosing(token.value))
		{
			depth--;
		}
	}

	return source.length;
}

private size_t lineBreaksBefore(const(char)[] source, size_t offset)
{
	import std.algorithm : count;
	import std.range : iota;

	return iota(offset).count!(i => endsLineBreak(source, i)
		&& !(source[i] == '\r' && i + 1 < source.length && source[i + 1] == '\n'));
}

bool endsLineBreak(const(char)[] source, size_t i)
{
	const isSeparatorEnd = i >= 2 && (source[i] == 0xA8 || source[i] == 0xA9)
		&& source[i - 1] == 0x80 && source[i - 2] == 0xE2;
	return source[i] == '\n' || source[i] == '\r' || isSeparatorEnd;
}

/// `[start, end)` offsets of the source text `expression` was parsed from.
size_t[2] extentOf(const(char)[] source, Expression expression)
{
	import dmd.visitor : StoppableVisitor;
	import dmd.visitor.postorder : walkPostorder;

	extern (C++) static final class LocationBounds : StoppableVisitor
	{
		alias visit = typeof(super).visit;
		const(char)[] source;
		size_t first = size_t.max, last;

		extern (D) this(const(char)[] source)
		{
			this.source = source;
		}

		override void visit(Expression e)
		{
			// literals dmd adds itself, such as the 1 of `i++`, have no location
			if (!e.loc.isValid)
			{
				return;
			}

			const offset = e.loc.fileOffset;

			if (offset < first)
			{
				first = offset;
			}

			const lastOffset = lastTokenStart(e, offset);

			if (lastOffset > last)
			{
				last = lastOffset;
			}
		}

		/// Where the last token of `e` itself starts, when it is not at `e.loc`.
		extern (D) size_t lastTokenStart(Expression e, size_t offset)
		{
			// the identifier of `a.b` has no location of its own
			if (auto dotId = e.isDotIdExp())
			{
				return tokenAfter(source, findToken(source, extentOf(source, dotId.e1)[1], TOK.dot).start).start;
			}

			// the operator of `i++` follows its operand
			if (auto post = e.isPostExp())
			{
				return tokenAt(source, extentOf(source, post.e1)[1]).start;
			}

			return offset;
		}
	}

	scope bounds = new LocationBounds(source);
	walkPostorder(expression, bounds);

	if (bounds.first == size_t.max)
	{
		return [0, 0];
	}

	return [bounds.first, balancedEnd(source, bounds.first, bounds.last)];
}

/// The token following the one starting at `offset`.
SourceToken tokenAfter(const(char)[] source, size_t offset)
{
	auto tokens = tokensFrom(source, offset);
	tokens.popFront();
	return tokens.front;
}

unittest
{
	import std.algorithm : map;
	import std.array : array;

	enum source = "int[] a = [1, (2 + 3)];\nfoo(a);";
	assert(tokensFrom(source, 0).map!(t => source[t.start .. t.end]).array
		== ["int", "[", "]", "a", "=", "[", "1", ",", "(", "2", "+", "3", ")", "]", ";",
			"foo", "(", "a", ")", ";"]);
	assert(tokenAt(source, 6) == SourceToken(TOK.identifier, 6, 7));
	assert(tokenAfter(source, 6) == SourceToken(TOK.assign, 8, 9));
	assert(findToken(source, 0, TOK.semicolon) == SourceToken(TOK.semicolon, 22, 23));
	assert(findToken(source, 30, TOK.assign).value == TOK.endOfFile);
	assert(findIdentifier(source, 0, "foo") == SourceToken(TOK.identifier, 24, 27));
}

unittest
{
	enum source = "int[] a = [1, (2 + 3)];\nfoo(a);";
	assert(balancedEnd(source, 10, 11) == 22);
	assert(typeBeforeName("{ public static @nogc @attr(1) const(int)[] foo(); }", 44) == [31, 43]);
	assert(declarationStart("struct S { /// doc\n\t@safe bool empty(); }", 30) == 20);
	assert(qualifiedNameEnd("import a.bc.d : x;", 7) == 13);
	assert(positionsOf(source, [10, 27]) == SourcePositions([1, 2], [11, 4]));
}

unittest
{
	import dmd.errorsink : ErrorSinkNull;
	import dmd.lexer : Lexer;
	import std.algorithm : all, map;
	import std.range : iota;

	static size_t nextLocationIndex()
	{
		return new Lexer(null, "".ptr, 0, 0, false, false, new ErrorSinkNull, null).baseLoc.startIndex;
	}

	enum source = "void f(bool a) { if (a) {} if (a) {} }";
	const before = nextLocationIndex();

	auto tokens = iota(50).map!(offset => tokenAt(source, offset % source.length));
	assert(tokens.all!(token => token.end <= source.length));

	assert(nextLocationIndex() - before <= 2 * (source.length + 1) + 1);
}

unittest
{
	import std.algorithm : all;
	import std.range : iota;

	enum source = "int\nvalue;";

	assert(iota(1000).all!(i => tokenAfter(source, 0).value == TOK.identifier));

	assert(lexerFor(source, false).baseLoc.lines.length <= 2);
}

unittest
{
	enum source = "int a = b;";
	auto first = tokensFrom(source, 0);
	auto second = tokensFrom(source, 6);
	first.popFront();
	second.popFront();
	first.popFront();
	assert(first.front == SourceToken(TOK.assign, 6, 7));
	assert(second.front == SourceToken(TOK.identifier, 8, 9));
}

unittest
{
	enum source = "a\rb\r\nc\nd\xE2\x80\xA8e";
	assert(positionsOf(source, [2, 5]) == SourcePositions([2, 3], [1, 1]));
	assert(positionsOf(source, [7, 11]) == SourcePositions([4, 5], [1, 1]));
}

unittest
{
	enum source = "int a; unittest { if (a) { } } void f() {} unittest {}";
	const extents = unittestExtents(source);
	assert(extents == [[7, 30], [43, 54]]);
	assert(isWithin(extents, 20));
	assert(!isWithin(extents, 30));
}

unittest
{
	enum source = "version (unittest) enum testing = true;\nvoid f() {}";
	assert(unittestExtents(source) == []);
}

unittest
{
	import std.algorithm : map;
	import std.array : array;

	enum source = "} // end\xE2\x80\xA8int n;";
	assert(tokensFrom(source, 0, true).map!(t => [t.start, t.end]).array == [[0, 1], [2, 8], [11, 14], [15, 16], [16, 17]]);
}
