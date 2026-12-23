module dscanner.analysis.unittest_string_name;

import dscanner.analysis.base;
import dscanner.analysis.source_range : SourceToken;
import dmd.tokens : TOK;

/// Suggests a Ddoc test name in place of a string attribute on a unittest.
extern (C++) final class UnittestStringNameCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"unittest_string_name_check";

	enum string KEY = "dscanner.style.unittest_string_name";
	enum string MESSAGE = "Name this unittest with a `///` comment instead of a string attribute.";
	enum string FIX_NAME = "Use a `///` comment";

	SourceToken[] tokens;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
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
		if (testCode == TestCode.skip)
		{
			return;
		}

		super.visit(declaration);
	}

	override void visit(AST.UserAttributeDeclaration attribute)
	{
		super.visit(attribute);

		auto name = TestNameAttribute.testName!AST(attribute);

		if (name is null)
		{
			return;
		}

		const atIndex = TestNameAttribute.lastAtBefore(tokens, name.loc.fileOffset);

		if (atIndex < 0)
		{
			return;
		}

		const span = AttributeSpan(tokens, atIndex);

		if (!span.isLiteralName(source) || TestNameReplacement(this).isGroupStart(span.last + 1))
		{
			return;
		}

		const size_t[2] range = [tokens[atIndex].start, tokens[span.last].end];
		addErrorMessage(range, KEY, MESSAGE, TestNameReplacement(this).commentFix(span, name));
	}

	private extern (D) static struct TestNameReplacement
	{
		UnittestStringNameCheck analyzer;

		/// Detects a block or section attribute by looking for `{` or `:` before the unittest.
		bool isGroupStart(size_t index)
		{
			size_t depth;

			foreach (token; analyzer.tokens[index .. $])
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
		size_t declarationStart(size_t tokenIndex)
		{
			auto index = tokenIndex;

			while (index > 0 && !TestNameAttribute.isDeclarationBoundary(analyzer.tokens[index - 1].value))
			{
				index--;
			}

			return index;
		}

		/// Combines edits at the same offset because fixes from different warnings are sorted only by start offset.
		AutoFix[] commentFix(AttributeSpan attribute, AST.StringExp name)
		{
			import dscanner.analysis.source_range : lineStartOf, isWhitespace;

			const attributeEnd = analyzer.tokens[attribute.last].end;
			const nextStart = attribute.last + 1 < analyzer.tokens.length
				? analyzer.tokens[attribute.last + 1].start : analyzer.source.length;
			const declarationOffset = analyzer.tokens[declarationStart(attribute.first)].start;
			const indent = analyzer.source[lineStartOf(analyzer.source, declarationOffset) .. declarationOffset];

			const isPlainLayout = indent.isWhitespace && analyzer.source[attributeEnd .. nextStart].isWhitespace
				&& !attribute.hasComment(analyzer.source);

			const text = name.sz == 1 ? name.peekString() : null;

			if (!TestNameAttribute.isCommentSafe(text) || !isPlainLayout)
			{
				return null;
			}

			const comment = ("/// " ~ text ~ lineEnding(analyzer.source) ~ indent).idup;

			const attributeStart = analyzer.tokens[attribute.first].start;

			if (declarationOffset == attributeStart)
			{
				return [AutoFix.replacement([attributeStart, nextStart], comment, FIX_NAME)];
			}

			return [AutoFix.insertionAt(declarationOffset, comment, FIX_NAME)
				.concat(AutoFix.replacement([attributeStart, nextStart], "", FIX_NAME))];
		}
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

	private SourceToken literalToken() const
	{
		SourceToken literal;

		foreach (token; tokens[first + 1 .. last + 1])
		{
			if (token.value == TOK.leftParenthesis || token.value == TOK.rightParenthesis || token.value == TOK.comma)
			{
				continue;
			}

			if (token.value != TOK.string_ || literal.value == TOK.string_)
			{
				return SourceToken.init;
			}

			literal = token;
		}

		return literal;
	}

	/// Checks for a single string literal, excluding tokens such as `__DATE__` that DMD also treats as strings.
	bool isLiteralName(const(char)[] source) const
	{
		import std.algorithm.searching : canFind;

		const literal = literalToken();
		return literal.value == TOK.string_ && "\"`rqx".canFind(source[literal.start]);
	}

	/// Whether a comment sits inside the attribute, outside its string literal.
	bool hasComment(const(char)[] source) const
	{
		import std.algorithm.searching : canFind;

		const literal = literalToken();
		return source[tokens[first].start .. literal.start].canFind('/')
			|| source[literal.end .. tokens[last].end].canFind('/');
	}
}

private struct TestNameAttribute
{
	/// Finds a named unittest through intervening declaration attributes, or returns null.
	static auto testName(AST)(AST.UserAttributeDeclaration attribute)
	{

		AST.StringExp none;

		if (attribute.atts is null || attribute.decl is null || attribute.decl.length != 1)
		{
			return none;
		}

		AST.StringExp name;

		foreach (expression; flatten!AST((*attribute.atts)[]))
		{
			auto literal = expression.isStringExp();

			if (literal is null)
			{
				continue;
			}

			if (name !is null)
			{
				return none;
			}

			name = literal;
		}

		if (name is null)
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

		return member.isUnitTestDeclaration() ? name : none;
	}

	/// The attribute values, with the tuples dmd builds for `@A @B` opened up.
	static AST.Expression[] flatten(AST)(AST.Expression[] expressions)
	{
		AST.Expression[] values;

		values.reserve(expressions.length);

		foreach (expression; expressions)
		{
			auto tuple = expression.isTupleExp();
			values ~= tuple is null ? [expression] : flatten!AST((*tuple.exps)[]);
		}

		return values;
	}

	/// Index of the last `@` token starting before `offset`, or -1.
	static ptrdiff_t lastAtBefore(const SourceToken[] tokens, size_t offset)
	{

		foreach_reverse (index, token; tokens)
		{
			if (token.value == TOK.at && token.start < offset)
			{
				return index;
			}
		}

		return -1;
	}

	static bool isDeclarationBoundary(TOK value)
	{
		return value == TOK.semicolon || value == TOK.leftCurly || value == TOK.rightCurly || value == TOK.colon;
	}

	/// Whether `text` can sit on one `///` line without ending it or hiding code.
	static bool isCommentSafe(const(char)[] text)
	{
		import std.encoding : isValid;
		import std.utf : byDchar;

		if (!text.length || !isValid(text))
		{
			return false;
		}

		foreach (character; text.byDchar)
		{
			const isLineSeparator = character == '\u2028' || character == '\u2029';

			if (character < ' ' || character == 0x7F || isLineSeparator)
			{
				return false;
			}
		}

		return true;
	}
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
	private size_t[] fixCounts(string code, TestCode testCode = TestCode.analyse)
	{
		import dscanner.analysis.rundmd : parseDmdModule;
		import dmd.astcodegen : ASTCodegen;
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

		auto check = new UnittestStringNameCheck!ASTCodegen(fileName, testCode);
		parseDmdModule(fileName, code).accept(check);
		auto counts = new size_t[check.messages.length];

		foreach (index, message; check.messages)
		{
			counts[index] = message.autofixes.length;
		}

		return counts;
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
	assert(fixCounts(`unittest { struct Nested { @("a") unittest {} } }`, TestCode.skip) == []);
	assert(fixCounts(`@("a") unittest {}`, TestCode.skip) == [1]);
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
