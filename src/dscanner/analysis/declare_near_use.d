module dscanner.analysis.declare_near_use;

import std.meta : AliasSeq;
import dscanner.analysis.base;
import dmd.identifier : Identifier;
import dmd.root.array : peekSlice;

/// Checks for local variables declared many lines before their first use
extern (C++) final class DeclareNearUseCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"declare_near_use_check";

	enum string KEY = "dscanner.style.declare_near_use";
	enum string MESSAGE = "Variable `%s` is declared %s lines before its first use; the maximum is %s.";

	immutable int maxDistance;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, int maxDistance = 5)
	{
		super(fileName, testCode);
		this.maxDistance = maxDistance;
	}

	private extern (D) struct Declaration
	{
		Identifier name;
		size_t line;
		size_t[2] range;
		bool isUsed;
		size_t blockLevel;
	}

	Declaration[] declarationsInScope;

	/// Start of the statement currently visited in each enclosing block, innermost last
	size_t[] statementStarts;

	override void visit(AST.CompoundStatement block)
	{
		const outerDeclarationCount = declarationsInScope.length;
		scope (success) declarationsInScope.length = outerDeclarationCount;
		statementStarts ~= size_t.max;

		foreach (statement; block.statements[])
		{
			if (statement is null)
			{
				continue;
			}

			statementStarts[$ - 1] = DeclarationLocations(source).statementStart(statement);
			statement.accept(this);
		}

		statementStarts.length--;
	}

	int functionDepth;

	override void visit(AST.FuncDeclaration func)
	{
		visitInFunctionScope(func, () => super.visit(func));
	}

	static foreach (NodeType; AliasSeq!(
		AST.CtorDeclaration, AST.DtorDeclaration, AST.StaticCtorDeclaration,
		AST.StaticDtorDeclaration, AST.InvariantDeclaration, AST.UnitTestDeclaration))
	{
		override void visit(NodeType func)
		{
			visitInFunctionScope(func, () => super.visit(func));
		}
	}

	extern (D) private void visitInFunctionScope(AST.FuncDeclaration func, scope void delegate() visitFunction)
	{
		const outerDeclarationCount = declarationsInScope.length;
		scope (success) declarationsInScope.length = outerDeclarationCount;
		auto functionType = func.type ? func.type.isTypeFunction() : null;

		auto parameters = functionType ? functionType.parameterList.parameters.peekSlice() : null;
		declarationsInScope.reserve(declarationsInScope.length + parameters.length);

		foreach (parameter; parameters)
		{
			if (parameter.ident !is null)
			{
				declarationsInScope ~= Declaration(parameter.ident, 0, [0, 0], isUsed: true);
		}
			}

		functionDepth++;
		visitFunction();
		functionDepth--;
	}

	override void visit(AST.TemplateDeclaration templateDeclaration)
	{
		const isEponymousFunction = templateDeclaration.members && templateDeclaration.members.length == 1
			&& (*templateDeclaration.members)[0].isFuncDeclaration() !is null;

		if (isEponymousFunction)
		{
			(*templateDeclaration.members)[0].accept(this);
		}
		else
			super.visit(templateDeclaration);
	}

	override void visit(AST.FuncLiteralDeclaration literal)
	{
		visit(cast(AST.FuncDeclaration) literal);
	}

	static foreach (NodeType; AliasSeq!(
		AST.StructDeclaration, AST.UnionDeclaration, AST.ClassDeclaration, AST.InterfaceDeclaration))
	{
		override void visit(NodeType aggregate)
		{
			const outerFunctionDepth = functionDepth;
			functionDepth = 0;
			super.visit(aggregate);
			functionDepth = outerFunctionDepth;
		}
	}

	override void visit(AST.ForStatement loop)
	{
		const outerDeclarationCount = declarationsInScope.length;
		scope (success) declarationsInScope.length = outerDeclarationCount;

		if (loop._init !is null)
		{
			loop._init.accept(this);
		}

		foreach (ref declaration; declarationsInScope[outerDeclarationCount .. $])
		{
			declaration.isUsed = true;
		}

		if (loop.condition !is null)
		{
			loop.condition.accept(this);
		}

		if (loop.increment !is null)
		{
			loop.increment.accept(this);
		}

		if (loop._body !is null)
		{
			loop._body.accept(this);
		}
	}

	override void visit(AST.CompoundDeclarationStatement declarators)
	{
		foreach (declarator; declarators.statements[])
		{
			declarator.accept(this);
		}
	}

	override void visit(AST.VarDeclaration variable)
	{
		super.visit(variable);

		if (functionDepth > 0)
		{
			declarationsInScope ~= Declaration(variable.ident,
				lines.physicalLine(source, DeclarationLocations(source).declarationEnd(variable)),
				nameRange(variable), blockLevel: statementStarts.length);
		}
	}

	override void visit(AST.IdentifierExp use)
	{
		DeclarationUsage(this).markUsed(use.ident, use.loc.fileOffset);
		super.visit(use);
	}

	override void visit(AST.TypeIdentifier use)
	{
		DeclarationUsage(this).markUsed(use.ident, use.loc.fileOffset);
		super.visit(use);
	}

	override void visit(AST.TypeSArray array)
	{
		array.dim.accept(this);
		super.visit(array);
	}

	private extern (D) static struct LineIndex
	{
		size_t[] newlineOffsets;
		bool hasScannedNewlines;

		size_t physicalLine(const(char)[] source, size_t offset)
		{
			import std.range : assumeSorted;

			if (!hasScannedNewlines)
			{
				newlineOffsets = lineBreakOffsets(source);
				hasScannedNewlines = true;
			}

			return newlineOffsets.assumeSorted.lowerBound(offset).length + 1;
		}
	}

	LineIndex lines;

	private extern (D) static struct DeclarationLocations
	{
		const(char)[] source;

		size_t statementStart(AST.Statement statement)
		{
			import dscanner.analysis.source_range : extentOf;

			auto expression = statement.isExpStatement();
			return expression is null || expression.exp is null ? statement.loc.fileOffset
				: extentOf(source, expression.exp)[0];
		}

		/// A multi-line initializer belongs to the declaration, so distances start at the `;` that ends it
		size_t declarationEnd(AST.VarDeclaration variable)
		{
			import dmd.tokens : TOK;
			import dscanner.analysis.source_range : tokensFrom;

			int depth;

			foreach (token; tokensFrom(source, variable.loc.fileOffset))
			{
				const isOpening = token.value == TOK.leftParenthesis || token.value == TOK.leftBracket
					|| token.value == TOK.leftCurly;
				const isClosing = token.value == TOK.rightParenthesis || token.value == TOK.rightBracket
					|| token.value == TOK.rightCurly;
				depth += isOpening - isClosing;

				const isSeparator = token.value == TOK.semicolon || token.value == TOK.comma;

				if (depth < 0 || (depth == 0 && isSeparator))
				{
					return token.start;
				}
			}

			return variable.loc.fileOffset;
		}
	}

	private extern (D) static struct DeclarationUsage
	{
		DeclareNearUseCheck analyzer;

		void markUsed(Identifier name, size_t useOffset)
		{
			import std.format : format;

			auto declaration = declarationNamed(name);

			if (declaration is null)
			{
				return;
			}

			const isInDeclarationBlock = declaration.blockLevel > 0
				&& declaration.blockLevel <= analyzer.statementStarts.length;
			const usingStatement = isInDeclarationBlock ? analyzer.statementStarts[declaration.blockLevel - 1]
				: useOffset;
			const distance = cast(int) (analyzer.lines.physicalLine(analyzer.source,
				usingStatement) - declaration.line);

			if (!declaration.isUsed && distance > analyzer.maxDistance)
			{
				analyzer.addErrorMessage(declaration.range, KEY,
					MESSAGE.format(declaration.name.toString(), distance, analyzer.maxDistance));
			}

			declaration.isUsed = true;
		}

		Declaration* declarationNamed(Identifier name)
		{
			foreach_reverse (ref declaration; analyzer.declarationsInScope)
			{
				if (declaration.name is name)
				{
					return &declaration;
				}
			}

			return null;
		}
	}
}

/// Offset of the last byte of every line break: LF, CR, CRLF, U+2028 and U+2029.
size_t[] lineBreakOffsets(const(char)[] source)
{
	import std.array : appender;

	auto offsets = appender!(size_t[])();

	foreach (index, character; source)
	{
		const isLoneCarriageReturn = character == '\r' && (index + 1 == source.length || source[index + 1] != '\n');
		const isUnicodeSeparator = index >= 2 && (character == '\xA8' || character == '\xA9')
			&& source[index - 2] == '\xE2' && source[index - 1] == '\x80';

		if (character == '\n' || isLoneCarriageReturn || isUnicodeSeparator)
		{
			offsets.put(index);
		}
	}

	return offsets.data;
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.declare_near_use_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			const int[] values = [
				1,
				2,
				3,
				4,
				5,
				6
			];
			use(values);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int[] items)
		{
			int total;
			foreach (item; items)
			{
				a();
				b();
				c();
				d();
				total += item;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto payload = 1;

			request()
				.post()
				.header()
				.header()
				.header()
				.send(payload);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto document = parse(`{
				"a": 1,
				"b": 2,
				"c": 3,
				"d": 4,
				"e": 5
			}`);
			use(document);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int count; /+
			    ^^^^^ [warn]: Variable `count` is declared 6 lines before its first use; the maximum is 5. +/
			a();
			b();
			c();
			d();
			count = 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int count; /+
			    ^^^^^ [warn]: Variable `count` is declared 6 lines before its first use; the maximum is 5. +/
			a();
			b();
			c();
			d();
			count = 1;
			count = 2;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int counter;

		void first() {}
		void second() {}
		void third() {}
		void fourth() {}
		void fifth() {}

		void test()
		{
			counter = 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Holder
		{
			int count;

			void first() {}
			void second() {}
			void third() {}
			void fourth() {}
			void fifth() {}

			void test()
			{
				count = 1;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			struct Local
			{
				int count;
				void first() {}
				void second() {}
				void third() {}
				void fourth() {}
				void fifth() {}
				void sixth() { count = 1; }
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (int index = 0; index < 10; index++)
			{
				a();
				b();
				c();
				d();
				e();
				f();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			for (int first = 0, second = 1; ; )
			{
				a();
				b();
				c();
				d();
				e();
				f();
				first = second;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int count)
		{
			a();
			b();
			c();
			d();
			e();
			f();
			count = 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int[] items)
		{
			foreach (item; items)
			{
				a();
				b();
				c();
				d();
				e();
				f();
				item = 1;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try
			{
				a();
			}
			catch (Exception problem)
			{
				b();
				c();
				d();
				e();
				f();
				g();
				problem.msg = "";
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (auto found = lookup())
			{
				a();
				b();
				c();
				d();
				e();
				f();
				found.touch();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			with (target)
			{
				a();
				b();
				c();
				d();
				e();
				f();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void first()
		{
			int count;
		}

		void second() {}
		void third() {}
		void fourth() {}
		void fifth() {}
		void sixth() {}

		void test()
		{
			count = 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			{
				int count;
			}
			a();
			b();
			c();
			d();
			e();
			f();
			count = 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			{
				int count;
			}
			a();
			b();
			c();
			d();
			e();
			f();
			{
				int count;
				count = 1;
			}
		}
	}c, sac);

	StaticAnalysisConfig lenient = disabledConfig();
	lenient.declare_near_use_check = Check.enabled;
	lenient.max_declaration_distance = 10;

	assertAnalyzerWarnings(q{
		void test()
		{
			int count;
			a();
			b();
			c();
			d();
			e();
			f();
			g();
			count = 1;
		}
	}c, lenient);

	assertAnalyzerWarnings(q{
		void test()
		{
			int count;
			string text = "count";
			auto quoted = `count`;
			// count
			/* count */
			int other = text.length; // count
			a();
			f();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int count;

			// blank and comment lines count as lines

			count = 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int count; /+
			    ^^^^^ [warn]: Variable `count` is declared 7 lines before its first use; the maximum is 5. +/

			// blank and comment lines count as lines

			/* still waiting */

			count = 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int count;
			a();
			b();
			c();
			d();
			count = 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int count; int doubled = count * 2;
			int next;
			next = 1;
			int last;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int count; /+
			    ^^^^^ [warn]: Variable `count` is declared 7 lines before its first use; the maximum is 5. +/
			a();
			b();
			c();
			d();
			e();
			if (condition)
			{
				count = 1;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int count; /+
			    ^^^^^ [warn]: Variable `count` is declared 6 lines before its first use; the maximum is 5. +/
			a();
			b();
			c();
			d();
			auto lambda = () => count;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int count; /+
			    ^^^^^ [warn]: Variable `count` is declared 6 lines before its first use; the maximum is 5. +/
			a();
			b();
			c();
			d();
			void inner() { count = 1; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			int near, far; /+
			          ^^^ [warn]: Variable `far` is declared 6 lines before its first use; the maximum is 5. +/
			a();
			b();
			c();
			near = 1;
			far = 2;
		}
	}c, sac);

	StaticAnalysisConfig strict = disabledConfig();
	strict.declare_near_use_check = Check.enabled;
	strict.max_declaration_distance = 0;

	assertAnalyzerWarnings(q{
		void test()
		{
			int count; /+
			    ^^^^^ [warn]: Variable `count` is declared 2 lines before its first use; the maximum is 0. +/
			count = 1;
			int other; int doubled = other * 2;
		}
	}c, strict);

	assertAnalyzerWarnings(q{
		void f(T)()
		{
			int n; /+
			    ^ [warn]: Variable `n` is declared 2 lines before its first use; the maximum is 0. +/
			n = 1;
		}
	}c, strict);

	assertAnalyzerWarnings(q{
		void f()
		{
			int n;
			void g(int n) { ++n; }
		}
	}c, strict);

	assertAnalyzerWarnings(q{
		void f()
		{
			enum width = 8; int[width] buf;
			assert(width > 0);
		}
	}c, strict);

	assertAnalyzerWarnings(q{
void f(int input)
{
	int value; /+
	    ^^^^^ [warn]: Variable `value` is declared 3 lines before its first use; the maximum is 0. +/
#line 1000
	value = input;
}
	}c, strict);

	assertAnalyzerWarnings(q{
		struct S
		{
			this(int i)
			{
				int n; /+
				    ^ [warn]: Variable `n` is declared 2 lines before its first use; the maximum is 0. +/
				n = i;
			}
		}
	}c, strict);

	assertAnalyzerWarnings(q{
		unittest
		{
			int n; /+
			    ^ [warn]: Variable `n` is declared 2 lines before its first use; the maximum is 0. +/
			n = 1;
		}
	}c, strict);

	assertAnalyzerWarnings(q{
		void f()
		{
			enum w = 4; int[w + 1] a;
			assert(w == 4);
		}
	}c, strict);
}

unittest
{
	assert(lineBreakOffsets("int n;\rn = 1;") == [6]);
	assert(lineBreakOffsets("a\r\nb\nc") == [2, 4]);
	assert(lineBreakOffsets("a\xE2\x80\xA8b\xE2\x80\xA9c") == [3, 7]);
	assert(lineBreakOffsets("abc").length == 0);
}
