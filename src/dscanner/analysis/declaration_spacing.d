module dscanner.analysis.declaration_spacing;

import dscanner.analysis.base;
import dscanner.analysis.source_range : Comments, DeclarationTerminator, SourceToken, declarationEnd, indentAt,
	lineEndingOf, tokensFrom;
import dmd.dsymbol : DSYM;
import dmd.tokens : TOK;

/// Checks blank lines between declarations, including declarations with bodies or their own Ddoc.
extern (C++) final class DeclarationSpacingCheck(AST) : BaseAnalyzerDmd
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
		DeclarationGroup(this).checkScope(mod.members);
	}

	private extern (D) static struct DeclarationExtent
	{
		const(char)[] source;

		size_t endOf(AST.Dsymbol symbol)
		{
			const start = symbol.loc.fileOffset;

			auto func = symbol.isFuncDeclaration();

			if (func && func.fbody is null)
			{
				return statementEnd(start);
			}

			if (func)
			{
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

			const hasOwnBody = hasAggregateOrEnumBody(symbol);
			return hasOwnBody ? bodyEnd(start) : statementEnd(start);
		}

		static bool hasAggregateOrEnumBody(AST.Dsymbol symbol)
		{
			return symbol.isAggregateDeclaration() !is null || symbol.isEnumDeclaration() !is null;
		}

		static bool hasBody(AST.Dsymbol symbol)
		{
			if (auto func = symbol.isFuncDeclaration())
			{
				return func.fbody !is null;
			}

			if (auto aggregate = symbol.isAggregateDeclaration())
			{
				return aggregate.members !is null;
			}

			if (auto enumDeclaration = symbol.isEnumDeclaration())
			{
				return enumDeclaration.members !is null;
			}

			return symbol.isTemplateDeclaration() !is null;
		}

		static bool hasOwnDocComment(AST.Dsymbol symbol)
		{
			import std.string : fromStringz, strip, toLower;

			auto comment = symbol.comment();
			return comment !is null && toLower(strip(comment.fromStringz)) != "ditto";
		}

		/// End of the declaration starting at `start`: its first top-level `;`.
		size_t statementEnd(size_t start)
		{
			return declarationEnd(source, start, DeclarationTerminator.semicolon);
		}

		/// End of the declaration starting at `start`: its first top-level `{ }` block, or `;` when it has none.
		size_t bodyEnd(size_t start)
		{
			return declarationEnd(source, start, DeclarationTerminator.block);
		}
	}

	private extern (D) static struct DeclarationGroup
	{
		DeclarationSpacingCheck analyzer;

		void checkScope(AST.Dsymbols* members)
		{
			Member[] flattened;
			collect(members, flattened);

			foreach (index; 1 .. flattened.length)
			{
				checkGap(flattened[index - 1], flattened[index]);
			}
		}

		void collect(AST.Dsymbols* members, ref Member[] flattened)
		{
			if (members is null)
			{
				return;
			}

			flattened.reserve(flattened.length + members.length);

			foreach (symbol; *members)
			{
				if (auto attribute = symbol.isAttribDeclaration())
				{
					collectAttribute(attribute, flattened);
					continue;
				}

				flattened ~= Member(symbol.loc.fileOffset, DeclarationExtent(analyzer.source).endOf(symbol),
					DeclarationExtent(analyzer.source).hasBody(symbol),
					DeclarationExtent(analyzer.source).hasOwnDocComment(symbol));

				if (auto aggregate = symbol.isAggregateDeclaration())
				{
					checkScope(aggregate.members);
				}

				if (auto templateDeclaration = symbol.isTemplateDeclaration())
				{
					checkScope(templateDeclaration.members);
				}
			}
		}

		void collectAttribute(AST.AttribDeclaration attribute, ref Member[] flattened)
		{
			auto declarations = attribute.decl;

			if (declarations is null)
			{
				const start = attribute.loc.fileOffset;
				flattened ~= Member(start, DeclarationExtent(analyzer.source).statementEnd(start));
				return;
			}

			collect(declarations, flattened);
			const isConditional = attribute.dsym == DSYM.conditionalDeclaration
				|| attribute.dsym == DSYM.staticIfDeclaration;

			if (isConditional)
			{
				collect((cast(AST.ConditionalDeclaration) cast(void*) attribute).elsedecl, flattened);
			}
		}

		void checkGap(Member previous, Member current)
		{
			import std.algorithm.searching : canFind, count;

			if (previous.end == current.end || previous.end > current.start)
			{
				return;
			}

			size_t gapStart = previous.end;
			SourceToken next;

			foreach (token; tokensFrom(analyzer.source, previous.end, Comments.include))
			{
				const isTrailingComment = token.value == TOK.comment && !analyzer.source[gapStart
					.. token.start].canFind('\n');

				if (!isTrailingComment)
				{
					next = token;
					break;
				}

				gapStart = token.end;
			}

			if (next.value == TOK.rightCurly || next.value == TOK.endOfFile || next.start > current.start)
			{
				return;
			}

			const gap = analyzer.source[gapStart .. next.start];
			const blankLines = cast(long) gap.count('\n') - 1;
			const needsOneBlankLine = previous.hasBody || current.hasBody || current.isDocumented;
			const isSpacedWell = needsOneBlankLine ? blankLines == 1 : blankLines <= 1;

			if (isSpacedWell)
			{
				return;
			}

			const indent = indentAt(analyzer.source, next.start);
			const lineEnding = lineEndingOf(analyzer.source);
			analyzer.addErrorMessage([next.start, next.end], KEY, MESSAGE,
				[AutoFix.replacement(gapStart, next.start, (lineEnding ~ lineEnding ~ indent).idup, FIX_NAME)]);
		}
	}
}

private struct Member
{
	size_t start;
	size_t end;
	bool hasBody;
	bool isDocumented;
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD, assertAutoFix;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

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
			^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: %s +/
			int after;
		}
	}c.format(
		DeclarationSpacingCheck!ASTCodegen.MESSAGE,
	), sac);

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
