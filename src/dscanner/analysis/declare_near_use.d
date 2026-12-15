module dscanner.analysis.declare_near_use;

import dscanner.analysis.base;
import dmd.identifier : Identifier;

/// Checks for local variables declared many lines before their first use
extern (C++) class DeclareNearUseCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"declare_near_use_check";

	enum string KEY = "dscanner.style.declare_near_use";
	enum string MESSAGE = "Variable `%s` is declared %s lines before its first use; the maximum is %s.";

	immutable int maxDistance;

	extern (D) this(string fileName, bool skipTests = false, int maxDistance = 5)
	{
		super(fileName, skipTests);
		this.maxDistance = maxDistance;
	}

	private extern (D) struct Declaration
	{
		Identifier name;
		int line;
		size_t[2] range;
		bool isUsed;
	}

	private Declaration[] declarationsInScope;

	override void visit(AST.CompoundStatement block)
	{
		const outerDeclarationCount = declarationsInScope.length;
		super.visit(block);
		declarationsInScope.length = outerDeclarationCount;
	}

	private int functionDepth;

	override void visit(AST.FuncDeclaration func)
	{
		functionDepth++;
		super.visit(func);
		functionDepth--;
	}

	override void visit(AST.FuncLiteralDeclaration literal)
	{
		visit(cast(AST.FuncDeclaration) literal);
	}

	mixin VisitAggregate!(AST.StructDeclaration);
	mixin VisitAggregate!(AST.UnionDeclaration);
	mixin VisitAggregate!(AST.ClassDeclaration);
	mixin VisitAggregate!(AST.InterfaceDeclaration);

	private template VisitAggregate(NodeType)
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
		if (loop._init !is null)
			loop._init.accept(this);
		foreach (ref declaration; declarationsInScope[outerDeclarationCount .. $])
			declaration.isUsed = true;
		if (loop.condition !is null)
			loop.condition.accept(this);
		if (loop.increment !is null)
			loop.increment.accept(this);
		if (loop._body !is null)
			loop._body.accept(this);
		declarationsInScope.length = outerDeclarationCount;
	}

	override void visit(AST.CompoundDeclarationStatement declarators)
	{
		foreach (declarator; declarators.statements[])
			declarator.accept(this);
	}

	override void visit(AST.VarDeclaration variable)
	{
		super.visit(variable);
		if (functionDepth > 0)
			declarationsInScope ~= Declaration(variable.ident, variable.loc.linnum, nameRange(variable));
	}

	override void visit(AST.IdentifierExp use)
	{
		import std.algorithm.searching : countUntil;
		import std.format : format;
		import std.range : retro;

		const reversedIndex = declarationsInScope.retro.countUntil!(declaration => declaration.name is use.ident);
		if (reversedIndex >= 0)
		{
			auto declaration = &declarationsInScope[$ - 1 - reversedIndex];
			const distance = use.loc.linnum - declaration.line;
			if (!declaration.isUsed && distance > maxDistance)
				addErrorMessage(declaration.range, KEY, MESSAGE.format(declaration.name.toString(), distance, maxDistance));
			declaration.isUsed = true;
		}
		super.visit(use);
	}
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
			    ^^^^^ [warn]: Variable `count` is declared 9 lines before its first use; the maximum is 5. +/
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
}
