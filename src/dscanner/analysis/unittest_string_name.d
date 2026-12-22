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

	private SourceToken[] tokens;

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.Module m)
	{
		import dscanner.analysis.source_range : tokensFrom;
		import std.array : array;

		tokens = tokensFrom(source, 0).array;
		super.visit(m);
	}

	override void visit(AST.UnitTestDeclaration declaration)
	{
		if (!skipTests)
		{
			super.visit(declaration);
		}
	}

	override void visit(AST.UserAttributeDeclaration attribute)
	{
		super.visit(attribute);

		auto name = testName!AST(attribute);

		if (name is null)
		{
			return;
		}

		const atIndex = lastAtBefore(tokens, name.loc.fileOffset);

		if (atIndex < 0)
		{
			return;
		}

		const span = AttributeSpan(tokens, atIndex);

		if (!span.isLiteralName(source) || isGroupStart(span.last + 1))
		{
			return;
		}

		const size_t[2] range = [tokens[atIndex].start, tokens[span.last].end];
		addErrorMessage(range, KEY, MESSAGE, commentFix(span, name));
	}

	/// Whether the tokens from `index` reach a `{` or `:` before `unittest`,
	/// so the attribute applies to a block or section.
	extern (D) private bool isGroupStart(size_t index)
	{
		size_t depth;

		foreach (token; tokens[index .. $])
		{
			if (depth == 0 && token.value == TOK.unittest_)
			{
				return false;
			}

			if (depth == 0 && (token.value == TOK.leftCurly || token.value == TOK.colon))
			{
				return true;
			}

			depth += token.value == TOK.leftParenthesis;
			depth -= token.value == TOK.rightParenthesis;
		}

		return true;
	}

	/// Index of the first token of the declaration holding the token at `index`.
	extern (D) private size_t declarationStart(size_t index)
	{
		while (index > 0 && !isDeclarationBoundary(tokens[index - 1].value))
		{
			index--;
		}

		return index;
	}

	/// Puts the name in a comment above the declaration and removes the
	/// attribute with the whitespace after it. A single replacement is used
	/// when both edits would start at the same offset, since fixes from
	/// several warnings are sorted by start offset only.
	extern (D) private AutoFix[] commentFix(AttributeSpan attribute, AST.StringExp name)
	{
		import dscanner.analysis.source_range : lineStartOf;
		import std.ascii : isWhite;
		import std.algorithm.searching : all;

		const text = name.sz == 1 ? name.peekString() : null;
		const attributeStart = tokens[attribute.first].start;
		const attributeEnd = tokens[attribute.last].end;
		const nextStart = attribute.last + 1 < tokens.length ? tokens[attribute.last + 1].start : source.length;
		const declarationOffset = tokens[declarationStart(attribute.first)].start;
		const indent = source[lineStartOf(source, declarationOffset) .. declarationOffset];

		const isPlainLayout = indent.all!isWhite && source[attributeEnd .. nextStart].all!isWhite
			&& !attribute.hasComment(source);

		if (!isCommentSafe(text) || !isPlainLayout)
		{
			return null;
		}

		const comment = ("/// " ~ text ~ lineEnding(source) ~ indent).idup;

		if (declarationOffset == attributeStart)
		{
			return [AutoFix.replacement([attributeStart, nextStart], comment, FIX_NAME)];
		}

		return [AutoFix.insertionAt(declarationOffset, comment, FIX_NAME)
			.concat(AutoFix.replacement([attributeStart, nextStart], "", FIX_NAME))];
	}
}

/// The tokens of one `@(...)` or `@"..."` attribute, by index.
private struct AttributeSpan
{
	const(SourceToken)[] tokens;
	size_t first, last;

	this(const(SourceToken)[] tokens, size_t atIndex)
	{
		this.tokens = tokens;
		first = last = atIndex;
		size_t depth;

		foreach (index; atIndex + 1 .. tokens.length)
		{
			depth += tokens[index].value == TOK.leftParenthesis;
			depth -= tokens[index].value == TOK.rightParenthesis;
			last = index;

			if (depth == 0)
			{
				break;
			}
		}
	}

	private auto content() const
	{
		import std.algorithm.iteration : filter;

		return tokens[first + 1 .. last + 1].filter!(token => token.value != TOK.leftParenthesis
			&& token.value != TOK.rightParenthesis && token.value != TOK.comma);
	}

	/// Whether the attribute holds one string literal and nothing else.
	/// dmd lexes `__DATE__` and friends as strings too.
	bool isLiteralName(const(char)[] source) const
	{
		import std.algorithm.searching : canFind, count;

		return content.count == 1 && content.front.value == TOK.string_
			&& "\"`rqx".canFind(source[content.front.start]);
	}

	/// Whether a comment sits inside the attribute, outside its string literal.
	bool hasComment(const(char)[] source) const
	{
		import std.algorithm.searching : canFind;

		const literal = content.front;
		return source[tokens[first].start .. literal.start].canFind('/')
			|| source[literal.end .. tokens[last].end].canFind('/');
	}
}

/// The string naming the unittest that `attribute` wraps, or null when
/// `attribute` is anything else. Other attributes such as `private`,
/// `extern(D)` or a second user attribute may sit between them.
private auto testName(AST)(AST.UserAttributeDeclaration attribute)
{
	import std.algorithm.iteration : filter;
	import std.algorithm.searching : count;

	AST.StringExp none;

	if (attribute.atts is null || attribute.decl is null || attribute.decl.length != 1)
	{
		return none;
	}

	auto strings = flatten!AST((*attribute.atts)[]).filter!(expression => expression.isStringExp() !is null);

	if (strings.count != 1)
	{
		return none;
	}

	AST.Dsymbol member = (*attribute.decl)[0];

	for (auto wrapper = member.isAttribDeclaration(); wrapper !is null; wrapper = member.isAttribDeclaration())
	{
		if (wrapper.decl is null || wrapper.decl.length != 1)
		{
			return none;
		}

		member = (*wrapper.decl)[0];
	}

	return member.isUnitTestDeclaration() ? strings.front.isStringExp() : none;
}

/// The attribute values, with the tuples dmd builds for `@A @B` opened up.
private AST.Expression[] flatten(AST)(AST.Expression[] expressions)
{
	AST.Expression[] values;

	foreach (expression; expressions)
	{
		auto tuple = expression.isTupleExp();
		values ~= tuple is null ? [expression] : flatten!AST((*tuple.exps)[]);
	}

	return values;
}

/// Index of the last `@` token starting before `offset`, or -1.
private ptrdiff_t lastAtBefore(const SourceToken[] tokens, size_t offset)
{
	import std.algorithm.searching : countUntil;
	import std.range : retro;

	const fromEnd = tokens.retro.countUntil!(token => token.value == TOK.at && token.start < offset);
	return fromEnd < 0 ? -1 : cast(ptrdiff_t) tokens.length - 1 - fromEnd;
}

private bool isDeclarationBoundary(TOK value)
{
	return value == TOK.semicolon || value == TOK.leftCurly || value == TOK.rightCurly || value == TOK.colon;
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

/// `\r\n` when the file's first line ends that way, `\n` otherwise.
private string lineEnding(const(char)[] source)
{
	import std.string : indexOf;

	const lineEnd = source.indexOf('\n');
	return lineEnd > 0 && source[lineEnd - 1] == '\r' ? "\r\n" : "\n";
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

	/// The number of fixes offered for each warning in `code`.
	private size_t[] fixCounts(string code, bool skipTests = false)
	{
		import dscanner.analysis.rundmd : parseDmdModule;
		import dmd.astcodegen : ASTCodegen;
		import std.algorithm.iteration : map;
		import std.array : array;
		import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
		import std.path : buildPath;
		import std.uuid : randomUUID;

		immutable scratchDir = buildPath(tempDir, "dscanner-test-" ~ randomUUID().toString());
		mkdirRecurse(scratchDir);
		scope (exit)
			rmdirRecurse(scratchDir);

		immutable fileName = buildPath(scratchDir, "test.d");
		write(fileName, code);

		auto check = new UnittestStringNameCheck!ASTCodegen(fileName, skipTests);
		parseDmdModule(fileName, code).accept(check);
		return check.messages.map!(message => message.autofixes.length).array;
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
	assert(fixCounts(`@(/* keep this rationale */ "a") unittest {}`) == [0]);
}

unittest
{
	assert(fixCounts(`unittest { struct Nested { @("a") unittest {} } }`, true) == []);
	assert(fixCounts(`@("a") unittest {}`, true) == [1]);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		struct Tag {}
		@(Tag, "a") unittest {}
		@("a") private { unittest {} }
		@("b") private:
		unittest {}
	}c, unittestStringNameConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		struct Tag {}
		@Tag @("a") unittest {} /+
		     ^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
		@("b") @Tag unittest {} /+
		^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
		@("c",) unittest {} /+
		^^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
		@("d") extern(D) unittest {} /+
		^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
		@("e") deprecated("reason") unittest {} /+
		^^^^^^ [warn]: Name this unittest with a `///` comment instead of a string attribute. +/
	}c, unittestStringNameConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAutoFix;

	assertAutoFix(q{
		struct Tag {}
		@Tag @("a") unittest {} // fix
		@("b") @Tag unittest {} // fix
		@("c",) unittest {} // fix
		@("d") extern(D) unittest {} // fix
		@safe @("e") unittest {} // fix
		/// Target
		void f() {}
		@safe
		@("f") unittest {} // fix
	}c, q{
		struct Tag {}
		/// a
		@Tag unittest {} // fix
		/// b
		@Tag unittest {} // fix
		/// c
		unittest {} // fix
		/// d
		extern(D) unittest {} // fix
		/// e
		@safe unittest {} // fix
		/// Target
		void f() {}
		/// f
		@safe
		unittest {} // fix
	}c, unittestStringNameConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAutoFix;
	import std.array : replicate;

	assertAutoFix("module review;\n" ~ "@(\"a\") unittest {} // fix\n".replicate(17),
		"module review;\n" ~ "/// a\nunittest {} // fix\n".replicate(17), unittestStringNameConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAutoFix;

	assertAutoFix("struct S\n{\n    @(\"a\") unittest {} // fix\n}\n",
		"struct S\n{\n    /// a\n    unittest {} // fix\n}\n", unittestStringNameConfig());
	assertAutoFix("module review;\r\n@(\"a\") unittest {} // fix",
		"module review;\r\n/// a\r\nunittest {} // fix", unittestStringNameConfig());
}
