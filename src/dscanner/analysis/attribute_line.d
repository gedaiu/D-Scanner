module dscanner.analysis.attribute_line;

import dscanner.analysis.base;

/// Checks that trailing attributes share the parameter list's line when they fit.
extern (C++) final class AttributeLineCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"attribute_line_check";

	enum string KEY = "dscanner.style.attribute_line";
	enum string MESSAGE = "Put the function attributes on the line of its parameter list.";
	enum string FIX_NAME = "Join the attributes to the parameter list";

	immutable int maxLineLength;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, int maxLineLength = 120)
	{
		super(fileName, testCode);
		this.maxLineLength = maxLineLength;
	}

	override void visit(AST.FuncDeclaration funcDecl)
	{
		if (funcDecl.fbody !is null)
		{
			checkAttributes(funcDecl.loc.fileOffset);
		}

		super.visit(funcDecl);
	}

	override void visit(AST.TemplateDeclaration templateDecl)
	{
		if (templateDecl.members is null)
		{
			return;
		}

		foreach (member; *templateDecl.members)
		{
			member.accept(this);
		}
	}

	extern (D) private void checkAttributes(size_t nameStart)
	{
		import dscanner.analysis.source_range : tokenAt;
		import dmd.tokens : TOK;
		import dscanner.analysis.source_range : isWhitespace;

		const nameEnd = tokenAt(source, nameStart).end;
		const parametersEnd = SignatureLayout(source).parameterListEnd(nameEnd);
		const first = tokenAt(source, parametersEnd);
		const gap = source[parametersEnd .. first.start];
		const hasAttributes = first.value != TOK.leftCurly;
		const isOnOwnLine = parametersEnd != nameEnd && hasAttributes && isWhitespace(gap)
			&& SignatureLayout(source).hasLineBreak(gap);

		if (!isOnOwnLine || !SignatureLayout(source).onlyAttributesBeforeBody(first.start)
			|| SignatureLayout(source).joinedLength(parametersEnd, first.start) > maxLineLength)
		{
			return;
		}

		const firstEnd = first.value == TOK.at ? tokenAt(source, first.end).end : first.end;
		addErrorMessage([first.start, firstEnd], KEY, MESSAGE,
			[AutoFix.replacement(parametersEnd, first.start, " ", FIX_NAME)]);
	}

	private extern (D) static struct SignatureLayout
	{
		const(char)[] source;

		/// End of the parameter list after the name, skipping the template parameter list before it
		size_t parameterListEnd(size_t nameEnd)
		{
			import dscanner.analysis.source_range : balancedEnd, tokenAt;
			import dmd.tokens : TOK;

			size_t end = nameEnd;

			foreach (_; 0 .. 2)
			{
				const next = tokenAt(source, end);

				if (next.value != TOK.leftParenthesis)
				{
					break;
				}

				end = balancedEnd(source, next.start, next.start);
			}

			return end;
		}

		/// True when the tokens from `start` up to the body's `{` are attributes, not a constraint or contract
		bool onlyAttributesBeforeBody(size_t start)
		{
			import dscanner.analysis.source_range : tokensFrom;
			import dmd.tokens : TOK;

			size_t depth;

			foreach (token; tokensFrom(source, start))
			{
				if (depth == 0 && token.value == TOK.leftCurly)
				{
					return true;
				}

				switch (token.value)
				{
				case TOK.if_, TOK.in_, TOK.out_, TOK.do_, TOK.goesTo, TOK.semicolon:
					return depth > 0;
				case TOK.leftParenthesis:
					depth++;
					break;
				case TOK.rightParenthesis:
					depth--;
					break;
				default:
					break;
				}
			}

			return false;
		}

		/// Length of the line the parameter list ends on once the attributes line is joined to it
		size_t joinedLength(size_t parametersEnd, size_t attributesStart)
		{
			import dscanner.analysis.source_range : lineStartOf;
			import std.string : stripRight;

			size_t attributesLineEnd = attributesStart;

			while (attributesLineEnd < source.length
				&& !hasLineBreak(source[attributesLineEnd .. attributesLineEnd + 1]))
			{
				attributesLineEnd++;
			}

			const before = source[lineStartOf(source, parametersEnd) .. parametersEnd];
			return before.length + 1 + source[attributesStart .. attributesLineEnd].stripRight.length;
		}

		static bool hasLineBreak(const(char)[] text)
		{
			import std.algorithm.searching : canFind;

			return text.canFind('\n') || text.canFind('\r');
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD, assertAutoFix;

	StaticAnalysisConfig sac = disabledConfig();
	sac.attribute_line_check = Check.enabled;

	assertAnalyzerWarnings(q{
		int sameLine(int value) pure @safe {
			return value;
		}

		int noAttributes(int value)
		{
			return value;
		}

		int constrained(T)(T value)
		if (is(T == int))
		{
			return value;
		}

		int contract(int value)
		in (value > 0)
		{
			return value;
		}

		int declaration(int value) pure @safe;
	}c, sac);

	assertAnalyzerWarnings(q{
		int parse(int value)
		pure @safe { /+
		^^^^ [warn]: Put the function attributes on the line of its parameter list. +/
			return value;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int parse(T)(T value)
		@safe nothrow { /+
		^^^^^ [warn]: Put the function attributes on the line of its parameter list. +/
			return value;
		}
	}c, sac);

	StaticAnalysisConfig narrow = sac;
	narrow.max_line_length = 30;
	assertAnalyzerWarnings(q{
		int parseLongName(int value)
		pure @safe {
			return value;
		}
	}c, narrow);

	assertAutoFix(q{
		struct Line
		{
			static Line parse(string text)
			pure @safe { // fix
				return Line.init;
			}
		}
	}c, q{
		struct Line
		{
			static Line parse(string text) pure @safe { // fix
				return Line.init;
			}
		}
	}c, sac);
}
