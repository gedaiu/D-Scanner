module dscanner.analysis.unittest_string_name;

import dscanner.analysis.base;
import dscanner.analysis.source_range : SourceToken;
import dmd.tokens : TOK;

/**
 * Checks for unittests named with a string attribute, `@("name") unittest`,
 * and suggests a `/// name` documentation comment instead.
 */
extern (C++) class UnittestStringNameCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"unittest_string_name_check";

	enum string KEY = "dscanner.style.unittest_string_name";
	enum string MESSAGE = "Name this unittest with a `///` comment instead of a string attribute.";
	enum string FIX_NAME = "Use a `///` comment";

	private size_t[] attributeStarts;

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.Module m)
	{
		import dscanner.analysis.source_range : tokensFrom;
		import std.algorithm.iteration : filter, map;
		import std.array : array;

		attributeStarts = tokensFrom(source, 0).filter!(token => token.value == TOK.at).map!(token => token.start).array;
		super.visit(m);
	}

	override void visit(AST.UserAttributeDeclaration attribute)
	{
		super.visit(attribute);

		auto name = testName!AST(attribute);
		if (name is null)
			return;

		const attributesBefore = attributeStarts.countBefore(name.loc.fileOffset);
		if (attributesBefore == 0)
			return;

		const attributeStart = attributeStarts[attributesBefore - 1];
		auto tokens = attributeTokens(attributeStart);
		if (!isLiteralName(source, tokens) || isGroupStart(tokens[$ - 1].end))
			return;

		const size_t[2] range = [attributeStart, tokens[$ - 1].end];
		addErrorMessage(range, KEY, MESSAGE, commentFix(range, name));
	}

	/// Tokens of the attribute starting with `@` at `start`, up to its closing parenthesis.
	extern (D) private SourceToken[] attributeTokens(size_t start)
	{
		import dscanner.analysis.source_range : tokensFrom;

		SourceToken[] tokens;
		size_t depth;
		foreach (token; tokensFrom(source, start))
		{
			tokens ~= token;
			depth += token.value == TOK.leftParenthesis;
			depth -= token.value == TOK.rightParenthesis;
			if (tokens.length > 1 && depth == 0)
				break;
		}
		return tokens;
	}

	/// Whether the attribute applies to a `:` section or a `{ }` block.
	extern (D) private bool isGroupStart(size_t attributeEnd)
	{
		import dscanner.analysis.source_range : tokensFrom;

		const next = tokensFrom(source, attributeEnd).front.value;
		return next == TOK.colon || next == TOK.leftCurly;
	}

	/// Moves the name into a comment above the line and removes the attribute
	/// with the whitespace after it.
	extern (D) private AutoFix[] commentFix(size_t[2] range, AST.StringExp name)
	{
		import dscanner.analysis.source_range : lineStartOf, tokensFrom;
		import std.ascii : isWhite;
		import std.algorithm.searching : all;
		import std.string : strip;

		const text = name.sz == 1 ? name.peekString() : null;
		const lineStart = lineStartOf(source, range[0]);
		const indent = source[lineStart .. range[0]];
		const nextToken = tokensFrom(source, range[1]).front;
		const isOnlyWhitespaceAfter = source[range[1] .. nextToken.start].all!isWhite;
		if (!isCommentSafe(text) || indent.strip.length || !isOnlyWhitespaceAfter)
			return null;

		const comment = indent ~ "/// " ~ text ~ lineEndingAt(source, range[0]);
		return [AutoFix.insertionAt(lineStart, comment.idup, FIX_NAME)
			.concat(AutoFix.replacement([range[0], nextToken.start], "", FIX_NAME))];
	}
}

/// The string naming the unittest that `attribute` wraps, or null when
/// `attribute` is anything else.
private auto testName(AST)(AST.UserAttributeDeclaration attribute)
{
	AST.StringExp none;
	if (attribute.atts is null || attribute.atts.length != 1)
		return none;
	if (attribute.decl is null || attribute.decl.length != 1)
		return none;

	AST.Dsymbol member = (*attribute.decl)[0];
	for (auto wrapper = member.isVisibilityDeclaration(); wrapper !is null; wrapper = member.isVisibilityDeclaration())
	{
		if (wrapper.decl is null || wrapper.decl.length != 1)
			return none;
		member = (*wrapper.decl)[0];
	}
	return member.isUnitTestDeclaration() ? (*attribute.atts)[0].isStringExp() : none;
}

/// Whether `tokens`, the attribute from `@` on, hold only parentheses around
/// one string literal. dmd lexes `__DATE__` and friends as strings too.
private bool isLiteralName(const(char)[] source, const SourceToken[] tokens)
{
	import std.algorithm.iteration : filter;
	import std.algorithm.searching : canFind, count;

	auto inner = tokens[1 .. $].filter!(token => token.value != TOK.leftParenthesis && token.value != TOK.rightParenthesis);
	return inner.count == 1 && inner.front.value == TOK.string_
		&& "\"`rqx".canFind(source[inner.front.start]);
}

/// Whether `text` can sit on one `///` line without ending it or hiding code.
private bool isCommentSafe(const(char)[] text)
{
	import std.algorithm.searching : all;
	import std.encoding : isValid;
	import std.utf : byDchar;

	return text.length && isValid(text)
		&& text.byDchar.all!(character => character >= ' ' && character != 0x7F
			&& character != '\u2028' && character != '\u2029');
}

/// `\r\n` when the line holding `offset` ends that way, `\n` otherwise.
private string lineEndingAt(const(char)[] source, size_t offset)
{
	import std.string : indexOf;

	const lineEnd = source[offset .. $].indexOf('\n');
	return lineEnd > 0 && source[offset + lineEnd - 1] == '\r' ? "\r\n" : "\n";
}

/// Number of entries in sorted `offsets` that are below `limit`.
private size_t countBefore(const size_t[] offsets, size_t limit)
{
	import std.algorithm.searching : countUntil;

	const index = offsets.countUntil!(offset => offset > limit);
	return index < 0 ? offsets.length : index;
}

version (unittest)
{
	private auto unittestStringNameConfig()
	{
		import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;

		StaticAnalysisConfig config = disabledConfig();
		config.unittest_string_name_check = Check.enabled;
		return config;
	}

	/// The fixes offered for each warning in `code`.
	private size_t[] fixCounts(string code)
	{
		import dscanner.analysis.rundmd : analyzeDmd, parseDmdModule;
		import dscanner.utils : getModuleName;
		import std.algorithm.iteration : map;
		import std.array : array;
		import std.file : remove, write;

		enum fileName = "unittest_string_name_test.d";
		write(fileName, code);
		scope (exit)
			remove(fileName);

		auto dmdModule = parseDmdModule(fileName, code);
		auto messages = analyzeDmd(fileName, dmdModule, getModuleName(dmdModule.md), unittestStringNameConfig());
		return messages[].map!(message => message.autofixes.length).array;
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		/// adds two numbers
		unittest {}
		@safe unittest {}
		@("not a test") void f() {}
		@("name", 1) unittest {}
		@(1) unittest {}
		struct Tag {}
		@Tag unittest {}
		@("group")
		{
			unittest {}
			unittest {}
		}
		@("single group")
		{
			unittest {}
		}
		@(__DATE__) unittest {}
	}c, unittestStringNameConfig());

	assertAnalyzerWarnings(q{
		@("section"):
		unittest {}
	}c, unittestStringNameConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		@"short" unittest {} /+
		^^^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
		@(("nested")) unittest {} /+
		^^^^^^^^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
		@(/* @todo */ "commented") unittest {} /+
		^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
		@("hidden") private unittest {} /+
		^^^^^^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
	}c, unittestStringNameConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		@("adds two numbers") unittest {} /+
		^^^^^^^^^^^^^^^^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
		struct S
		{
			@("reads the field") /+
			^^^^^^^^^^^^^^^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
			@safe unittest {}
		}
	}c, unittestStringNameConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAutoFix;

	assertAutoFix(q{
		@("adds two numbers") unittest {} // fix
		struct S
		{
			@("reads the field") @safe unittest {} // fix
		}
	}c, q{
		/// adds two numbers
		unittest {} // fix
		struct S
		{
			/// reads the field
			@safe unittest {} // fix
		}
	}c, unittestStringNameConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAutoFix;

	assertAutoFix(q{
		@"short" unittest {} // fix
		int keep;
		@(("nested")) unittest {} // fix
		@("hidden") private unittest {} // fix
		@("says \"hi\"") unittest {} // fix
		@(r"x)y") unittest {} // fix
		@(q{foo(bar)}) unittest {} // fix
	}c, q{
		/// short
		unittest {} // fix
		int keep;
		/// nested
		unittest {} // fix
		/// hidden
		private unittest {} // fix
		/// says "hi"
		unittest {} // fix
		/// x)y
		unittest {} // fix
		/// foo(bar)
		unittest {} // fix
	}c, unittestStringNameConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAutoFix;

	assertAutoFix("@(\"name\") unittest {} // fix\r\nint keep;\r\n",
		"/// name\r\nunittest {} // fix\r\nint keep;\r\n", unittestStringNameConfig());
}

unittest
{
	assert(fixCounts(`@("a\u2028b") unittest {}`) == [0]);
	assert(fixCounts(`@("a\0b") unittest {}`) == [0]);
	assert(fixCounts(`@("a\xFFb") unittest {}`) == [0]);
	assert(fixCounts(`@("two\nlines") unittest {}`) == [0]);
	assert(fixCounts("@(\"name\") /// existing docs\nunittest {}") == [0]);
	assert(fixCounts(`int x; @("name") unittest {}`) == [0]);
	assert(fixCounts(`@("name") unittest {}`) == [1]);
}
