/// Helpers for finding the source text that dmd AST nodes were parsed from.
///
/// dmd only records where a node starts (and for binary expressions, where
/// the operator is), so warning ranges are recovered by re-lexing the source.
/// Every function taking `source` expects it to be followed by a 0 byte in
/// memory, as string literals and `BaseAnalyzerDmd.source` are.
module dscanner.analysis.source_range;

import dmd.statement : Statement;
import dmd.expression : Expression;
import dmd.lexer : Lexer;
import dmd.tokens : TOK, Token;

/// Selects the terminator of a declaration.
enum DeclarationTerminator
{
	/// Stop at the next top-level semicolon.
	semicolon,
	/// Also stop at the end of a declaration body.
	block
}

/// Controls whether the lexer emits comment tokens.
enum Comments
{
	/// Skip comment tokens.
	omit,
	/// Yield comment tokens alongside other tokens.
	include
}

/// Which tokens a file-based analyzer needs from the lexer.
package enum FileTokens
{
	/// Skip comments, whitespace and EOF.
	syntax,
	/// Keep the EOF sentinel.
	syntaxWithEnd,
	/// Keep whitespace between syntax tokens.
	whitespace,
	/// Keep comments, whitespace and EOF.
	all
}

package Token[] lexFileTokens(string fileName, FileTokens mode = FileTokens.syntax)
{
	import dmd.errorsink : ErrorSinkNull;
	import dmd.globals : global;
	import dscanner.utils : readFile;
	import std.array : appender;

	auto bytes = readFile(fileName) ~ '\0';
	const comments = mode == FileTokens.all;
	const whitespace = comments || mode == FileTokens.whitespace;
	scope lexer = new Lexer(null, cast(char*) bytes, 0, bytes.length, comments, comments,
		whitespace, new ErrorSinkNull, &global.compileEnv);
	auto tokens = appender!(Token[])();

	while (lexer.nextToken() != TOK.endOfFile)
	{
		tokens.put(lexer.token);
	}

	if (comments || mode == FileTokens.syntaxWithEnd)
	{
		tokens.put(lexer.token);
	}

	return tokens.data;
}

/// A token and the byte offsets `[start, end)` it occupies in the source.
struct SourceToken
{
	/// Token kind emitted by the DMD lexer.
	TOK value;

	/// Byte offsets of the half-open token span.
	size_t start, end;
}

/// Half-open range of the written type before `nameOffset`, excluding leading attributes.
size_t[2] typeBeforeName(const(char)[] source, size_t nameOffset)
{
	import std.algorithm : canFind;

	auto tokens = tokensFrom(source, declarationStart(source, nameOffset));

	void skipAttribute(TOK kind)
	{
		tokens.popFront();

		// `@name`, `@name(args)` and `extern(C)`
		if (kind == TOK.at && !tokens.empty)
		{
			tokens.popFront();
		}

		if (!tokens.empty && tokens.front.value == TOK.leftParenthesis)
		{
			tokens = tokensFrom(source, balancedEnd(source, tokens.front.start, tokens.front.start));
		}
	}

	static immutable attributes = [TOK.public_, TOK.private_, TOK.protected_, TOK.package_,
		TOK.export_, TOK.static_, TOK.final_, TOK.override_, TOK.abstract_, TOK.synchronized_,
		TOK.deprecated_, TOK.pure_, TOK.nothrow_, TOK.extern_, TOK.at];

	size_t[2] type = [size_t.max, nameOffset];

	while (!tokens.empty && tokens.front.start < nameOffset)
	{
		const token = tokens.front;

		if (type[0] == size_t.max && attributes.canFind(token.value))
		{
			skipAttribute(token.value);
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

/// Lexes from `offset` up to EOF, yielding `TOK.comment` only in `Comments.include` mode.
auto tokensFrom(const(char)[] source, size_t offset, Comments comments = Comments.omit)
{
	import std.algorithm : startsWith;
	import std.string : indexOf;

	static struct Tokens
	{
		Lexer lexer;
		const(char)[] source;
		SourceToken front;

		bool empty() const
		{
			return front.value == TOK.endOfFile;
		}


		void popFront()
		{
			lexNextFrom(front.end);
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
			front = SourceToken(lexer.token.value, lexer.token.ptr - source.ptr,
				TokenCursor.endOfToken(source, lexer.p - source.ptr));
		}
	}

	auto tokens = Tokens(TokenCursor.lexerFor(source, comments), source);
	tokens.lexNextFrom(offset == 0 && source.startsWith("#!") ? source.indexOf('\n') + 1 : offset);
	return tokens;
}

private struct TokenCursor
{
	/// Reuse lexers because DMD never frees the source location table entry reserved by a new lexer.
	static Lexer lexerFor(const(char)[] source, Comments comments)
	{
		import dmd.errorsink : ErrorSinkNull;

		static Lexer[2] lexers;
		static const(char)* cachedBase;
		static size_t cachedLength;

		const base = source.ptr;
		const length = source.length;

		if (cachedBase != base || cachedLength != length)
		{
			lexers = [null, null];
			cachedBase = base;
			cachedLength = length;
		}

		if (!lexers[comments])
		{
			lexers[comments] = new Lexer(null, base, 0, length, doDocComment: false,
				commentToken: comments == Comments.include, new ErrorSinkNull, null);
		}

		return lexers[comments];
	}

	/// dmd leaves a line comment ended by U+2028 or U+2029 pointing at the last byte of the separator
	static size_t endOfToken(const(char)[] source, size_t end)
	{
		const isInsideSeparator = end >= 2 && (source.ptr[end] == 0xA8 || source.ptr[end] == 0xA9)
			&& source[end - 1] == 0x80 && source[end - 2] == 0xE2;
		return isInsideSeparator ? end - 2 : end;
	}

	static SourceToken firstToken(const(char)[] source, size_t offset, scope bool delegate(SourceToken) matches)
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

	static bool isOpening(TOK value)
	{
		return value == TOK.leftParenthesis || value == TOK.leftBracket || value == TOK.leftCurly;
	}

	static bool isClosing(TOK value)
	{
		return value == TOK.rightParenthesis || value == TOK.rightBracket || value == TOK.rightCurly;
	}
}

/// Finds the declaration's first token, including attributes and the return type.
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

/// Finds the first identifier named `name` at or after `offset`, or returns an EOF token.
SourceToken findIdentifier(const(char)[] source, size_t offset, const(char)[] name)
{
	return TokenCursor.firstToken(source, offset,
		(SourceToken token) => token.value == TOK.identifier && source[token.start .. token.end] == name);
}

/// Finds the exclusive end, following brackets opened through `lastTokenStart` to their closing tokens.
size_t balancedEnd(const(char)[] source, size_t start, size_t lastTokenStart)
{
	size_t depth;

	foreach (token; tokensFrom(source, start))
	{
		if (TokenCursor.isOpening(token.value))
		{
			depth++;
		}
		else if (TokenCursor.isClosing(token.value) && depth > 0)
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

/// `[start, end)` of every `unittest` block, from the keyword to the closing brace.
size_t[2][] unittestExtents(const(char)[] source)
{
	import std.array : appender;

	auto extents = appender!(size_t[2][])();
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
		const size_t[2] extent = [token.start, balancedEnd(source, opening, opening)];
		extents.put(extent);
	}

	return extents.data;
}

/// Finds the first token of kind `value` at or after `offset`, or returns an EOF token.
SourceToken findToken(const(char)[] source, size_t offset, TOK value)
{
	return TokenCursor.firstToken(source, offset, (SourceToken token) => token.value == value);
}

/// Whether `offset` lies inside one of `extents`.
bool isWithin(const size_t[2][] extents, size_t offset)
{
	foreach (extent; extents)
	{
		if (extent[0] <= offset && offset < extent[1])
		{
			return true;
		}
	}

	return false;
}

/// Whether the text consists entirely of ASCII whitespace.
package bool isWhitespace(const(char)[] text)
{
	import std.ascii : isWhite;

	foreach (character; text)
	{
		if (!isWhite(character))
		{
			return false;
		}
	}

	return true;
}

/// 1-based lines and byte columns of a `[start, end)` offset pair.
struct SourcePositions
{
	/// Line and column coordinates for the two endpoints.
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

/// Skips horizontal indentation without consuming a line break.
package size_t skipIndentation(const(char)[] source, size_t offset)
{
	size_t cursor = offset;

	while (cursor < source.length && (source[cursor] == ' ' || source[cursor] == '\t'))
	{
		cursor++;
	}

	return cursor;
}

/// The whitespace before the first token on the line holding `offset`
const(char)[] indentAt(const(char)[] source, size_t offset)
{

	const lineStart = lineStartOf(source, offset);
	const line = source[lineStart .. offset];

	foreach (index, character; line)
	{
		if (character != ' ' && character != '\t')
		{
			return line[0 .. index];
		}
	}

	return line;
}

/// One indent level: a tab when the owner line is tab indented, otherwise the file's smallest space indent
const(char)[] indentUnit(const(char)[] source, const(char)[] ownerIndent)
{
	import std.algorithm : min;
	import std.string : lineSplitter, stripLeft;

	if (ownerIndent.length > 0 && ownerIndent[0] == '\t')
	{
		return "\t";
	}

	size_t smallest = size_t.max;

	foreach (line; source.lineSplitter)
	{
		const content = line.stripLeft;

		if (line.length && line[0] == ' ' && content.length)
		{
			smallest = min(smallest, cast(size_t)(content.ptr - line.ptr));
		}
	}

	return smallest == size_t.max ? "\t" : "          "[0 .. smallest];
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
	return declarationEnd(source, offset, DeclarationTerminator.semicolon);
}

package size_t declarationEnd(const(char)[] source, size_t offset, DeclarationTerminator terminator)
{
	size_t depth;

	foreach (token; tokensFrom(source, offset))
	{
		if (depth == 0 && token.value == TOK.semicolon)
		{
			return token.end;
		}

		if (terminator == DeclarationTerminator.block && depth == 0 && token.value == TOK.leftCurly)
		{
			return balancedEnd(source, token.start, token.start);
		}

		if (TokenCursor.isOpening(token.value))
		{
			depth++;
		}

		if (TokenCursor.isClosing(token.value) && depth == 0)
		{
			return token.start;
		}

		if (TokenCursor.isClosing(token.value))
		{
			depth--;
		}
	}

	return source.length;
}

private size_t lineBreaksBefore(const(char)[] source, size_t offset)
{

	size_t breaks;

	foreach (index; 0 .. offset)
	{
		breaks += endsLineBreak(source, index)
			&& !(source[index] == '\r' && index + 1 < source.length && source[index + 1] == '\n');
	}

	return breaks;
}

/// Offset just past the statement, following nested bodies and `else` branches through the AST
size_t statementEnd(const(char)[] source, Statement statement)
{
	if (auto ifStatement = statement.isIfStatement())
	{
		return statementEnd(source, ifStatement.elsebody is null ? ifStatement.ifbody : ifStatement.elsebody);
	}

	if (auto loop = statement.isForStatement())
	{
		return statementEnd(source, loop._body);
	}

	if (auto loop = statement.isForeachStatement())
	{
		return statementEnd(source, loop._body);
	}

	if (auto loop = statement.isForeachRangeStatement())
	{
		return statementEnd(source, loop._body);
	}

	if (auto loop = statement.isWhileStatement())
	{
		return statementEnd(source, loop._body);
	}

	if (auto switchStatement = statement.isSwitchStatement())
	{
		return statementEnd(source, switchStatement._body);
	}

	if (auto tryFinally = statement.isTryFinallyStatement())
	{
		return statementEnd(source, tryFinally.finalbody);
	}

	if (auto tryCatch = statement.isTryCatchStatement())
	{
		return statementEnd(source, (*tryCatch.catches)[$ - 1].handler);
	}

	if (auto conditional = statement.isConditionalStatement())
	{
		return statementEnd(source, conditional.elsebody is null ? conditional.ifbody : conditional.elsebody);
	}

	if (auto staticLoop = statement.isStaticForeachStatement())
	{
		return statementEnd(source, staticLoop.sfe.aggrfe is null ? staticLoop.sfe.rangefe : staticLoop.sfe.aggrfe);
	}

	if (auto doLoop = statement.isDoStatement())
	{
		return statementEnd(source, statementEnd(source, doLoop._body));
	}

	if (auto withStatement = statement.isWithStatement())
	{
		return statementEnd(source, withStatement._body);
	}

	if (auto synchronizedStatement = statement.isSynchronizedStatement())
	{
		return statementEnd(source, synchronizedStatement._body);
	}

	if (auto scopeGuard = statement.isScopeGuardStatement())
	{
		return statementEnd(source, scopeGuard.statement);
	}

	if (auto debugStatement = statement.isDebugStatement())
	{
		return statementEnd(source, debugStatement.statement);
	}

	if (auto label = statement.isLabelStatement())
	{
		return statementEnd(source, label.statement);
	}

	const start = statement.loc.fileOffset;
	const isBlock = statement.isScopeStatement() !is null || statement.isCompoundStatement() !is null;
	return isBlock ? balancedEnd(source, start, start)
		: statementEnd(source, start);
}

/// Tests whether this byte finishes a source line break.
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
		static struct TokenOffsets
		{
			size_t first = size_t.max;
			size_t last;
		}

		TokenOffsets offsets;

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

			if (offset < offsets.first)
			{
				offsets.first = offset;
			}

			const lastOffset = lastTokenStart(e, offset);

			if (lastOffset > offsets.last)
			{
				offsets.last = lastOffset;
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

	if (bounds.offsets.first == size_t.max)
	{
		return [0, 0];
	}

	return [bounds.offsets.first, balancedEnd(source, bounds.offsets.first, bounds.offsets.last)];
}

/// The token following the one starting at `offset`.
SourceToken tokenAfter(const(char)[] source, size_t offset)
{
	auto tokens = tokensFrom(source, offset);
	tokens.popFront();
	return tokens.front;
}

version (unittest)
private string[] tokenTexts(string source)
{
	import std.array : appender;

	auto words = appender!(string[]);

	foreach (token; tokensFrom(source, 0))
	{
		words.put(source[token.start .. token.end]);
	}

	return words.data;
}

unittest
{
	enum source = "int[] a = [1, (2 + 3)];\nfoo(a);";
	assert(tokenTexts(source) == ["int", "[", "]", "a", "=", "[", "1", ",", "(", "2", "+", "3", ")", "]", ";",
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

version (unittest)
private bool tokenEndsInBounds(string source, size_t repetitions)
{
	foreach (offset; 0 .. repetitions)
	{
		if (tokenAt(source, offset % source.length).end > source.length)
		{
			return false;
		}
	}

	return true;
}

unittest
{
	import dmd.errorsink : ErrorSinkNull;
	import dmd.lexer : Lexer;
	import std.algorithm : all;

	static size_t nextLocationIndex()
	{
		return new Lexer(null, "".ptr, 0, 0, doDocComment: false, commentToken: false,
			new ErrorSinkNull, null).baseLoc.startIndex;
	}

	enum source = "void f(bool a) { if (a) {} if (a) {} }";
	const before = nextLocationIndex();

	assert(tokenEndsInBounds(source, 50));

	assert(nextLocationIndex() - before <= 2 * (source.length + 1) + 1);
}

version (unittest)
private bool repeatedNextToken(string source, size_t repetitions, TOK expected)
{
	foreach (iteration; 0 .. repetitions)
	{
		if (tokenAfter(source, 0).value != expected)
		{
			return false;
		}
	}

	return true;
}

unittest
{

	enum source = "int\nvalue;";

	assert(repeatedNextToken(source, 1000, TOK.identifier));

	auto location = TokenCursor.lexerFor(source, Comments.omit).baseLoc;
	assert(location.lines.length <= 2);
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

version (unittest)
private size_t[2][] tokenSpansWithComments(string source)
{
	import std.array : appender;

	auto spans = appender!(size_t[2][]);

	foreach (token; tokensFrom(source, 0, Comments.include))
	{
		size_t[2] span = [token.start, token.end];
		spans.put(span);
	}

	return spans.data;
}

unittest
{
	enum source = "} // end\xE2\x80\xA8int n;";
	assert(tokenSpansWithComments(source) == [[0, 1], [2, 8], [11, 14], [15, 16], [16, 17]]);
}
