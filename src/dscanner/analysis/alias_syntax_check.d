//          Copyright Brian Schott (Hackerpilot) 2016.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.alias_syntax_check;

import dscanner.analysis.base;
import dmd.tokens;

/// Flags aliases written with the target before the name.
extern(C++) final class AliasSyntaxCheck(AST) : BaseAnalyzerDmd
{
	mixin AnalyzerInfo!"alias_syntax_check";
	alias visit = BaseAnalyzerDmd.visit;

	extern(D) this(string fileName)
	{
		super(fileName);
	}

	override void visit(AST.AliasDeclaration ad)
	{
		import dscanner.analysis.source_range : findToken;

		// `alias a, b;` declares one AliasDeclaration per identifier, all at the `alias` token
		if (ad.loc.fileOffset == lastReportedOffset)
		{
			return;
		}

		auto tokens = AliasDeclarator.lexAliasBody(source, ad.loc.fileOffset);

		if (tokens.length == 0 || AliasDeclarator.hasTopLevelAssign(tokens))
		{
			return;
		}

		lastReportedOffset = ad.loc.fileOffset;
		const replacement = AliasDeclarator.newSyntax(source, tokens);
		AutoFix[] autofixes;

		if (replacement.length)
		{
			autofixes ~= AutoFix.replacement(tokens[0].start, tokens[$ - 1].end, replacement,
				"Rewrite alias to use assignment syntax");
		}

		const declarationEnd = findToken(source, tokens[$ - 1].end, TOK.semicolon).end;
		addErrorMessage([ad.loc.fileOffset, declarationEnd], KEY,
				"Prefer the new \"'alias' identifier '=' type ';'\" syntax"
				~ " to the old \"'alias' type identifier ';'\" syntax.", autofixes);
	}

private:
	enum KEY = "dscanner.style.alias_syntax";

	public extern(D) size_t lastReportedOffset = size_t.max;
}

private struct AliasToken
{
	TOK value;
	size_t depth;
	size_t start, end;
}

private struct AliasDeclarator
{
	/// Lexes the tokens between the `alias` at `offset` and the closing `;`, recording their nesting depth.
	static AliasToken[] lexAliasBody(const(char)[] source, size_t offset)
	{
		import dscanner.analysis.source_range : tokensFrom;
		import std.range : drop;

		import std.array : appender;

		auto tokens = appender!(AliasToken[])();
		size_t depth;

		foreach (token; tokensFrom(source, offset).drop(1))
		{
			if (token.value == TOK.semicolon && depth == 0)
			{
				break;
			}

			if (token.value == TOK.rightParenthesis || token.value == TOK.rightBracket || token.value == TOK.rightCurly)
			{
				depth--;
			}

			tokens.put(AliasToken(token.value, depth, token.start, token.end));

			if (token.value == TOK.leftParenthesis || token.value == TOK.leftBracket || token.value == TOK.leftCurly)
			{
				depth++;
			}
		}

		return tokens.data;
	}

	static bool hasTopLevelAssign(const AliasToken[] tokens)
	{
		foreach (token; tokens)
		{
			if (token.value == TOK.assign && token.depth == 0)
			{
				return true;
			}
		}

		return false;
	}

	/// Rewrites an old-style alias, returning null if its declared names cannot be identified.
	static string newSyntax(const(char)[] source, const AliasToken[] tokens)
	{
		import std.array : appender, join;
		import std.string : strip, stripRight;

		const tokenText = (const AliasToken token) => source[token.start .. token.end];
		string assignments(const(AliasToken)[] names, string type)
		{
			auto parts = new string[names.length];

			foreach (index, name; names)
			{
				parts[index] = (tokenText(name) ~ " = " ~ type).idup;
			}

			return parts.join(", ");
		}

		auto aliasNames = appender!(AliasToken[])();

		foreach (index, token; tokens)
		{
			if (token.value == TOK.comma && token.depth == 0)
			{
				aliasNames.put(tokens[index - 1]);
			}
		}

		if (aliasNames.data.length)
		{
			aliasNames.put(tokens[$ - 1]);
			auto identifiers = aliasNames.data;
			return assignments(identifiers, source[tokens[0].start .. identifiers[0].start].strip.idup);
		}

		if (tokens[$ - 1].value == TOK.identifier && (tokens.length < 2 || tokens[$ - 2].value != TOK.at))
		{
			return assignments(tokens[$ - 1 .. $], source[tokens[0].start .. tokens[$ - 1].start].stripRight.idup);
		}

		const paramsIndex = findParameterList(tokens);

		if (paramsIndex == 0)
		{
			return null;
		}

		auto identifiers = tokens[paramsIndex - 1 .. paramsIndex];
		const target = (source[tokens[0].start .. identifiers[0].start].stripRight
			~ source[tokens[paramsIndex].start .. tokens[$ - 1].end]).idup;
		return assignments(identifiers, target);
	}

	/// Index of the `(` opening the parameter list of `type ident(params)`, or 0.
	static size_t findParameterList(const AliasToken[] tokens)
	{
		foreach (i; 1 .. tokens.length)
		{
			const isOpenParen = tokens[i].value == TOK.leftParenthesis && tokens[i].depth == 0;

			if (isOpenParen && tokens[i - 1].value == TOK.identifier)
			{
				return i;
			}
		}

		return 0;
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD, assertAutoFix;
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import std.stdio : stderr;
	import std.format : format;

	enum expectedMessage = "Prefer the new \"'alias' identifier '=' type ';'\" syntax to the old "
		~ "\"'alias' type identifier ';'\" syntax.";

	StaticAnalysisConfig sac = disabledConfig();
	sac.alias_syntax_check = Check.enabled;
	assertAnalyzerWarnings(q{
		alias int abcde; /+
		^^^^^^^^^^^^^^^^ [warn]: %s+/
		alias abcde = int;
		alias xyz[] a, b; /+
		^^^^^^^^^^^^^^^^^ [warn]: %s+/
		alias a = xyz, b = xyz;
		alias void Func(); /+
		^^^^^^^^^^^^^^^^^^ [warn]: %s+/
		alias Func = void();
		alias tem(T) = T!int;
	}c.format(
		expectedMessage,
		expectedMessage,
		expectedMessage,
	), sac);

	assertAutoFix(q{
		alias T * PT; // fix
		alias int[f(1, 2) + 3] sa; // fix
		alias void Func(int i) pure @safe; // fix
		alias extern (C) void function() FP; // fix
		alias xyz a, b; // fix
	}c, q{
		alias PT = T *; // fix
		alias sa = int[f(1, 2) + 3]; // fix
		alias Func = void(int i) pure @safe; // fix
		alias FP = extern (C) void function(); // fix
		alias a = xyz, b = xyz; // fix
	}c, sac);

	stderr.writeln("Unittest for AliasSyntaxCheck passed.");
}
