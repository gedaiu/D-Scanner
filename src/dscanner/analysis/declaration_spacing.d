module dscanner.analysis.declaration_spacing;

import dscanner.analysis.base;
import dscanner.analysis.source_range : balancedEnd, lineStartOf, SourceToken, tokensFrom;
import dmd.dsymbol : DSYM;
import dmd.tokens : TOK;

/**
 * Checks the blank lines between declarations in module, aggregate and template scopes.
 * A declaration with a body (function, unittest, aggregate, template, enum) needs exactly one
 * blank line before and after it, and so does a declaration with its own doc comment (not `ditto`);
 * other declarations may be grouped, but never with more than one blank line between them.
 */
extern (C++) class DeclarationSpacingCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"declaration_spacing_check";

	enum string KEY = "dscanner.style.declaration_spacing";
	enum string MESSAGE = "Separate this declaration from the previous one with exactly one blank line.";
	enum string FIX_NAME = "Use one blank line";

	extern (D) this(string fileName)
	{
		super(fileName);
	}

	override void visit(AST.Module mod)
	{
		checkScope(mod.members);
	}

	extern (D) private void checkScope(AST.Dsymbols* members)
	{
		Member[] flattened;
		collect(members, flattened);
		foreach (index; 1 .. flattened.length)
			checkGap(flattened[index - 1], flattened[index]);
	}

	extern (D) private void collect(AST.Dsymbols* members, ref Member[] flattened)
	{
		if (members is null)
			return;

		foreach (symbol; *members)
		{
			if (auto attribute = symbol.isAttribDeclaration())
			{
				collectAttribute(attribute, flattened);
				continue;
			}

			flattened ~= Member(symbol.loc.fileOffset, endOf(symbol), hasBody(symbol), hasOwnDocComment(symbol));
			if (auto aggregate = symbol.isAggregateDeclaration())
				checkScope(aggregate.members);
			if (auto templateDeclaration = symbol.isTemplateDeclaration())
				checkScope(templateDeclaration.members);
		}
	}

	extern (D) private void collectAttribute(AST.AttribDeclaration attribute, ref Member[] flattened)
	{
		if (attribute.decl is null)
		{
			const start = attribute.loc.fileOffset;
			flattened ~= Member(start, statementEnd(start), false, false);
			return;
		}

		collect(attribute.decl, flattened);
		const isConditional = attribute.dsym == DSYM.conditionalDeclaration
			|| attribute.dsym == DSYM.staticIfDeclaration;
		if (isConditional)
			collect((cast(AST.ConditionalDeclaration) cast(void*) attribute).elsedecl, flattened);
	}

	extern (D) private size_t endOf(AST.Dsymbol symbol)
	{
		const start = symbol.loc.fileOffset;
		if (auto func = symbol.isFuncDeclaration())
		{
			if (func.fbody is null)
				return statementEnd(start);

			const closing = func.endloc.fileOffset;
			const endsWithBrace = closing > start && closing < source.length && source[closing] == '}';
			return endsWithBrace ? closing + 1 : bodyEnd(start);
		}

		if (auto templateDeclaration = symbol.isTemplateDeclaration())
		{
			auto members = templateDeclaration.members;
			const isFunctionTemplate = members !is null && members.length == 1
				&& (*members)[0].isFuncDeclaration() !is null;
			return isFunctionTemplate ? endOf((*members)[0]) : bodyEnd(start);
		}

		const hasOwnBody = symbol.isAggregateDeclaration() !is null || symbol.isEnumDeclaration() !is null;
		return hasOwnBody ? bodyEnd(start) : statementEnd(start);
	}

	extern (D) private static bool hasBody(AST.Dsymbol symbol)
	{
		if (auto func = symbol.isFuncDeclaration())
			return func.fbody !is null;
		if (auto aggregate = symbol.isAggregateDeclaration())
			return aggregate.members !is null;
		if (auto enumDeclaration = symbol.isEnumDeclaration())
			return enumDeclaration.members !is null;
		return symbol.isTemplateDeclaration() !is null;
	}

	extern (D) private static bool hasOwnDocComment(AST.Dsymbol symbol)
	{
		import std.string : fromStringz, strip, toLower;

		auto comment = symbol.comment();
		return comment !is null && comment.fromStringz.strip.toLower != "ditto";
	}

	/// End of the declaration starting at `start`: its first top-level `;`.
	extern (D) private size_t statementEnd(size_t start)
	{
		return scanEnd(start, false);
	}

	/// End of the declaration starting at `start`: its first top-level `{ }` block, or `;` when it has none.
	extern (D) private size_t bodyEnd(size_t start)
	{
		return scanEnd(start, true);
	}

	extern (D) private size_t scanEnd(size_t start, bool endsAtBlock)
	{
		size_t depth;
		foreach (token; tokensFrom(source, start))
		{
			if (depth == 0 && token.value == TOK.semicolon)
				return token.end;
			if (depth == 0 && endsAtBlock && token.value == TOK.leftCurly)
				return balancedEnd(source, token.start, token.start);
			if (isOpening(token.value))
				depth++;
			if (isClosing(token.value) && depth == 0)
				return token.start;
			if (isClosing(token.value))
				depth--;
		}
		return source.length;
	}

	extern (D) private void checkGap(Member previous, Member current)
	{
		import std.algorithm.searching : canFind, count;

		if (previous.end == current.end || previous.end > current.start)
			return;

		size_t gapStart = previous.end;
		SourceToken next;
		foreach (token; tokensFrom(source, previous.end, true))
		{
			const isTrailingComment = token.value == TOK.comment && !source[gapStart .. token.start].canFind('\n');
			if (!isTrailingComment)
			{
				next = token;
				break;
			}
			gapStart = token.end;
		}

		if (next.value == TOK.rightCurly || next.value == TOK.endOfFile || next.start > current.start)
			return;

		const gap = source[gapStart .. next.start];
		const blankLines = cast(long) gap.count('\n') - 1;
		const needsOneBlankLine = previous.hasBody || current.hasBody || current.isDocumented;
		const isSpacedWell = needsOneBlankLine ? blankLines == 1 : blankLines <= 1;
		if (isSpacedWell)
			return;

		const indent = indentOf(next.start);
		const lineEnding = source.canFind("\r\n") ? "\r\n" : "\n";
		addErrorMessage([next.start, next.end], KEY, MESSAGE,
			[AutoFix.replacement(gapStart, next.start, (lineEnding ~ lineEnding ~ indent).idup, FIX_NAME)]);
	}

	/// The whitespace before the first token on the line holding `offset`
	extern (D) private const(char)[] indentOf(size_t offset)
	{
		import std.algorithm.searching : countUntil;

		const lineStart = lineStartOf(source, offset);
		const line = source[lineStart .. offset];
		const indentLength = line.countUntil!(character => character != ' ' && character != '\t');
		return indentLength < 0 ? line : line[0 .. indentLength];
	}
}

private struct Member
{
	size_t start;
	size_t end;
	bool hasBody;
	bool isDocumented;
}

private bool isOpening(TOK value)
{
	return value == TOK.leftParenthesis || value == TOK.leftBracket || value == TOK.leftCurly;
}

private bool isClosing(TOK value)
{
	return value == TOK.rightParenthesis || value == TOK.rightBracket || value == TOK.rightCurly;
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD, assertAutoFix;

	StaticAnalysisConfig sac = disabledConfig();
	sac.declaration_spacing_check = Check.enabled;

	assertAnalyzerWarnings(q{
		import std.stdio;
		import std.range;

		int first;
		int second;
		alias Number = int;

		void a() {}

		/// documented
		@safe void b()
		{
			int local;


			int spaced;
		}

		unittest {} // trailing

		struct S
		{
			int field;

			void method() {}
		}

		class C(T) : Object
		{
			this() {}

			void run(int delegate() callback = () { return 1; }) {}
		}

		enum E { a, b }

		void contract()
		in { }
		do { }

		auto twice(int x) => x * 2;

		template T(U)
		{
			alias T = U;
		}

		void generic(T)(T value)
		in (value > 0)
		{
		}

		private:

		void hidden() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		interface Calendar
		{
			int now();
			int today();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Change
		{
			/// The item before the change
			int before;

			/// The item after the change
			int after;
			/// ditto
			int afterCopy;
			int undocumented;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void a() {}
		void b() {} /+
		^^^^ [warn]: Separate this declaration from the previous one with exactly one blank line. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Change
		{
			/// The item before the change
			int before;
			/** The item after the change */ /+
			^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Separate this declaration from the previous one with exactly one blank line. +/
			int after;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void a() {}


		void b() {} /+
		^^^^ [warn]: Separate this declaration from the previous one with exactly one blank line. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		int first;


		int second; /+
		^^^ [warn]: Separate this declaration from the previous one with exactly one blank line. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		int field;
		void method() {} /+
		^^^^ [warn]: Separate this declaration from the previous one with exactly one blank line. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		void method() {}
		int field; /+
		^^^ [warn]: Separate this declaration from the previous one with exactly one blank line. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		void a() {}
		/** documented */ /+
		^^^^^^^^^^^^^^^^^ [warn]: Separate this declaration from the previous one with exactly one blank line. +/
		void b() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct S
		{
			void a() {}
			void b() {} /+
			^^^^ [warn]: Separate this declaration from the previous one with exactly one blank line. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void a() {}
		private: /+
		^^^^^^^ [warn]: Separate this declaration from the previous one with exactly one blank line. +/
		void b() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		unittest {}
		unittest {} /+
		^^^^^^^^ [warn]: Separate this declaration from the previous one with exactly one blank line. +/
	}c, sac);

	assertAutoFix(q{
		void a() {}
		void b() {} // fix
	}c, q{
		void a() {}

		void b() {} // fix
	}c, sac);

	assertAutoFix(q{
		/// The item before the change
		int before;
		/** The item after the change */ // fix
		int after;
	}c, q{
		/// The item before the change
		int before;

		/** The item after the change */ // fix
		int after;
	}c, sac);

	assertAutoFix(q{
		int first;



		int second; // fix
	}c, q{
		int first;

		int second; // fix
	}c, sac);

	assertAutoFix(q{
		void a() {} void b() {} // fix
	}c, q{
		void a() {}

		void b() {} // fix
	}c, sac);

	assertAutoFix("void a() {}\r\nvoid b() {} // fix\r\n", "void a() {}\r\n\r\nvoid b() {} // fix\r\n", sac);
}
