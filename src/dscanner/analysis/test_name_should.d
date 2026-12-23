module dscanner.analysis.test_name_should;

import dscanner.analysis.base;
import dscanner.analysis.source_range : SourceToken, tokensFrom, Comments;
import dscanner.analysis.test_scope : testCallNames;
import dmd.tokens : TOK;

/// Flags the word `should` in unittest documentation and trial test names.
extern (C++) final class TestNameShouldCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"test_name_should_check";

	enum string KEY = "dscanner.style.test_name_should";
	enum string MESSAGE = "Test name uses \"should\"; state the outcome directly, like \"returns 5 when "
		~ "given 2 and 3\".";
	enum string FIX_NAME = "State the outcome";

	extern (D) this(string fileName)
	{
		super(fileName);
	}

	override void visit(AST.Module mod)
	{
		import std.array : array;

		auto tokens = tokensFrom(source, 0, Comments.include).array;
		import std.array : appender;

		auto docComments = appender!(SourceToken[])();

		foreach (index, token; tokens)
		{
			if (token.value == TOK.comment && TestNameTokens.isDocComment(source[token.start .. token.end]))
			{
				docComments.put(token);
				continue;
			}

			if (token.value == TOK.comment)
			{
				continue;
			}

			if (token.value == TOK.unittest_ && !TestNameTokens.follows(tokens, index, TOK.leftParenthesis))
			{
				TestNameDiagnostic(this).checkDocNames(docComments.data);
			}
			else if (TestNameDiagnostic(this).isTestCallName(tokens, index))
			{
				TestNameDiagnostic(this).checkName(tokens[index + 2]);
			}

			if (TestNameTokens.endsDeclaration(token.value))
			{
				docComments.clear();
			}
		}
	}

	private extern (D) static struct TestNameDiagnostic
	{
		TestNameShouldCheck analyzer;

		void checkDocNames(SourceToken[] comments)
		{
			foreach (comment; comments)
			{
				checkName(comment);
			}
		}

		void checkName(SourceToken name)
		{
			const start = name.start;
			const text = analyzer.source[start .. name.end];
			auto rewrite = shouldRewrite(text);

			if (rewrite.shouldStart < 0)
			{
				return;
			}

			const shouldStart = start + rewrite.shouldStart;
			auto fixes = rewrite.fixesAt(start, FIX_NAME);
			analyzer.addErrorMessage([shouldStart, shouldStart + "should".length], KEY, MESSAGE, fixes);
		}

		bool isTestCallName(const SourceToken[] tokens, size_t index)
		{
			import std.algorithm.searching : canFind;

			const isCall = tokens[index].value == TOK.identifier && index + 2 < tokens.length
				&& tokens[index + 1].value == TOK.leftParenthesis && tokens[index + 2].value == TOK.string_;
			return isCall && !TestNameTokens.follows(tokens, index, TOK.dot)
				&& testCallNames.canFind(analyzer.source[tokens[index].start .. tokens[index].end]);
		}
	}
}

private struct TestNameTokens
{
	static bool follows(const SourceToken[] tokens, size_t index, TOK previous)
	{

		foreach_reverse (token; tokens[0 .. index])
		{
			if (token.value != TOK.comment)
			{
				return token.value == previous;
			}
		}

		return false;
	}

	static bool endsDeclaration(TOK value)
	{
		return value == TOK.semicolon || value == TOK.leftCurly || value == TOK.rightCurly || value == TOK.colon;
	}

	static bool isDocComment(const(char)[] text)
	{
		import std.algorithm.searching : startsWith;

		return text.startsWith("///") || (text.startsWith("/**") && text != "/**/")
			|| (text.startsWith("/++") && text != "/++/");
	}
}

/// Where "should" sits in a test name and how to rewrite the phrase around it
struct ShouldRewrite
{
	/// Offset of the word to rewrite, or a negative value when absent.
	ptrdiff_t shouldStart = -1;

	/// Byte range to replace in the test name.
	size_t[2] range;

	/// Text to substitute for the selected range.
	string replacement;

	/// Maps the replacement within the name back to its source file.
	AutoFix[] fixesAt(size_t start, string title) const
	{
		if (replacement is null)
		{
			return null;
		}

		return [AutoFix.replacement(start + range[0], start + range[1], replacement, title)];
	}

}

/// Finds the first "should" in `text` and the outcome phrase that replaces "[it] should [not] verb"
ShouldRewrite shouldRewrite(const(char)[] text)
{
	import std.algorithm.searching : canFind;
	import std.regex : matchFirst, regex;
	import std.string : indexOf;
	import std.uni : toLower;

	static phrase = regex(
		`\b(?:([Ii]t)\s+)?([Ss]hould)(n't|\s+not)?\s+(?:((?!(?:apply|reply|supply|multiply|rely|comply|fly)\b)`
		~ `\w+ly|still|also|always|only|now|just|never|really)\s+)?(\w+)(\s+able\s+to\b)?`);
	static bare = regex(`\b[Ss]hould\b`);

	auto found = matchFirst(text, phrase);

	if (found.empty)
	{
		auto alone = matchFirst(text, bare);
		return alone.empty ? ShouldRewrite.init : ShouldRewrite(alone.pre.length);
	}

	const start = found.pre.length;
	const verb = found[5].toLower;

	const shouldStart = start + found[0].indexOf(found[2]);

	if (["the", "a", "an", "this", "that", "these", "those", "its"].canFind(verb))
	{
		return ShouldRewrite(shouldStart);
	}

	const isNegated = found[3].length > 0;
	const adverb = found[4].length ? found[4] ~ " " : "";
	const isAbility = verb == "be" && found[6].length > 0;
	string outcome;

	if (isAbility)
	{
		outcome = isNegated ? "cannot" : "can";
	}
	else if (verb == "be")
	{
		outcome = (isNegated ? "is not " : "is ") ~ adverb.idup;
	}
	else
		outcome = isNegated ? ("does not " ~ adverb ~ verb).idup : adverb.idup ~ OutcomeVerb.thirdPerson(verb);

	const capitalized = found[1].length ? found[1][0] == 'I' : found[2][0] == 'S';
	return ShouldRewrite(shouldStart, [start, start + found[0].length],
		(capitalized ? OutcomeVerb.capitalize(outcome) : outcome).stripRightSpace);
}

private struct OutcomeVerb
{
	static string thirdPerson(const(char)[] verb)
	{
		import std.algorithm.searching : endsWith;

		switch (verb)
		{
		case "have":
			return "has";
		case "do":
			return "does";
		case "go":
			return "goes";
		default:
			break;
		}

		import std.string : indexOf;

		const isConsonantY = verb.length > 1 && verb.endsWith("y") && "aeiou".indexOf(verb[$ - 2]) < 0;

		if (isConsonantY)
		{
			return (verb[0 .. $ - 1] ~ "ies").idup;
		}

		if (verb.endsWith("s", "x", "z", "ch", "sh", "o"))
		{
			return (verb ~ "es").idup;
		}

		return (verb ~ "s").idup;
	}

	static string capitalize(string text)
	{
		import std.ascii : toUpper;

		return text.length ? toUpper(text[0]) ~ text[1 .. $] : text;
	}
}

private string stripRightSpace(string text)
{
	import std.string : stripRight;

	return text.stripRight;
}

unittest
{
	assert(shouldRewrite("no outcome here") == ShouldRewrite.init);
	assert(shouldRewrite("shoulder pads") == ShouldRewrite.init);
	assert(shouldRewrite("it should").shouldStart == 3);
	assert(shouldRewrite("it should").replacement is null);
	assert(shouldRewrite("should return 5").replacement == "returns");
	assert(shouldRewrite("It should return 5").replacement == "Returns");
	assert(shouldRewrite("It should return 5").shouldStart == 3);
	assert(shouldRewrite("Should match").replacement == "Matches");
}

unittest
{
	assert(shouldRewrite("should not throw").replacement == "does not throw");
	assert(shouldRewrite("shouldn't throw").replacement == "does not throw");
	assert(shouldRewrite("should be empty").replacement == "is");
	assert(shouldRewrite("should not be empty").replacement == "is not");
	assert(shouldRewrite("should be able to log in").replacement == "can");
	assert(shouldRewrite("should not be able to log in").replacement == "cannot");
	assert(shouldRewrite("should have a name").replacement == "has");
	assert(shouldRewrite("should correctly return").replacement == "correctly returns");
}

unittest
{
	assert(shouldRewrite("should apply").replacement == "applies");
	assert(shouldRewrite("should obey").replacement == "obeys");
	assert(shouldRewrite("should fetch").replacement == "fetches");
	assert(shouldRewrite("should apply the change").replacement == "applies");
	assert(shouldRewrite("should still allow filters").replacement == "still allows");
	assert(shouldRewrite("should the filename be the id").replacement is null);
	assert(shouldRewrite("should the filename be the id").shouldStart == 0);
	assert(shouldRewrite("when empty, it should fail").range == [12, 26]);
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD, assertAutoFix;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	StaticAnalysisConfig sac = disabledConfig();
	sac.test_name_should_check = Check.enabled;

	assertAnalyzerWarnings(q{
		/// returns 5 when given 2 and 3
		unittest {}

		/// it should be documented, but this is a function
		void work() { it("returns 5", {}); x.it("should fail", {}); }

		// it should not matter in a plain comment
		unittest {}

		version (unittest) {}
	}c, sac);

	assertAnalyzerWarnings(q{
		/** It should return 5 */ /+
		       ^^^^^^ [warn]: %s +/
		unittest {}

		void suite()
		{
			describe("the parser", {
				it("should parse numbers", {}); /+
				    ^^^^^^ [warn]: %s +/
			});
		}
	}c.format(
		TestNameShouldCheck!ASTCodegen.MESSAGE,
		TestNameShouldCheck!ASTCodegen.MESSAGE,
	), sac);

	assertAutoFix(q{
		/** It should return 5 when given 2 and 3 */ // fix
		@safe unittest {}
	}c, q{
		/** Returns 5 when given 2 and 3 */ // fix
		@safe unittest {}
	}c, sac);

	assertAutoFix(q{
		void suite() { it("should not throw for empty input", {}); } // fix
	}c, q{
		void suite() { it("does not throw for empty input", {}); } // fix
	}c, sac);
}
