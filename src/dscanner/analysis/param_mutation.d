module dscanner.analysis.param_mutation;

import dscanner.analysis.base;
import dmd.identifier : Identifier;

/// Checks for reassignment of by-value function parameters
extern (C++) final class ParamMutationCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"param_mutation_check";

	enum string KEY = "dscanner.style.param_mutation";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.FuncDeclaration func)
	{
		parameters.withParameterNames(parameters.byValueParameterNames(func), () => super.visit(func));
	}

	override void visit(AST.CtorDeclaration constructor)
	{
		parameters.withParameterNames(parameters.byValueParameterNames(constructor), () => super.visit(constructor));
	}

	override void visit(AST.FuncLiteralDeclaration literal)
	{
		visit(cast(AST.FuncDeclaration) literal);
	}

	override void visit(AST.TemplateDeclaration templ)
	{
		auto member = singleTemplateMember(templ);
		auto func = member ? member.isFuncDeclaration() : null;
		const isEponymous = func && func.ident == templ.ident;
		const isAggregate = member && member.isAggregateDeclaration();
		auto names = isEponymous ? parameters.byValueParameterNames(func) : isAggregate
			? [] : parameters.parameterNames;
		parameters.withParameterNames(names, () => super.visit(templ));
	}

	override void visit(AST.StructDeclaration aggregate)
	{
		parameters.withParameterNames([], () => super.visit(aggregate));
	}

	override void visit(AST.ClassDeclaration aggregate)
	{
		parameters.withParameterNames([], () => super.visit(aggregate));
	}

	override void visit(AST.AssignExp assignment)
	{
		reportIfParameter(assignment.e1);
		super.visit(assignment);
	}

	override void visit(AST.BinAssignExp assignment)
	{
		reportIfParameter(assignment.e1);
		super.visit(assignment);
	}

	override void visit(AST.PreExp expression)
	{
		reportIfParameter(expression.e1);
		super.visit(expression);
	}

	override void visit(AST.PostExp expression)
	{
		reportIfParameter(expression.e1);
		super.visit(expression);
	}

	extern (D) private void reportIfParameter(AST.Expression target)
	{
		import std.format : format;

		auto identifier = target.isIdentifierExp();

		if (identifier is null || !parameters.isParameter(identifier.ident))
		{
			return;
		}

		const name = identifier.ident.toString();
		const start = identifier.loc.fileOffset;
		addErrorMessage([start, start + name.length], KEY,
			format!"Parameter `%s` is reassigned; use a local variable instead."(name));
	}

	private extern (D) static struct ParameterScope
	{
		Identifier[] parameterNames;

		bool isParameter(Identifier name)
		{
			foreach (parameter; parameterNames)
			{
				if (parameter is name)
				{
					return true;
				}
			}

			return false;
		}

		void withParameterNames(Identifier[] names, scope void delegate() visitScope)
		{
			auto outerParameterNames = parameterNames;
			parameterNames = names;
			visitScope();
			parameterNames = outerParameterNames;
		}

		static Identifier[] byValueParameterNames(AST.FuncDeclaration func)
		{
			import dmd.astenums : STC;

			auto functionType = func.type.isTypeFunction();

			if (functionType is null || functionType.parameterList.parameters is null)
			{
				return [];
			}

			enum aliasingStorageClasses = STC.ref_ | STC.out_;
			import std.array : appender;

			auto names = appender!(Identifier[])();

			foreach (parameter; *functionType.parameterList.parameters)
			{
				if (parameter.ident !is null && !(parameter.storageClass & aliasingStorageClasses))
				{
					names.put(parameter.ident);
				}
			}

			return names.data;
		}
	}

	ParameterScope parameters;
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.param_mutation_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			p = 0; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			p += 1; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p, int[] items)
		{
			p -= 1; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p *= 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p /= 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p %= 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p ^^= 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p &= 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p |= 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p ^= 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p <<= 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p >>= 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p >>>= 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(string p)
		{
			p ~= "x"; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			++p; /+
			  ^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			p++; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			--p; /+
			  ^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
			p--; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(ref int p)
		{
			p = 0;
			p += 1;
			++p;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(out int p)
		{
			p = 0;
			p++;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(T)(auto ref T p)
		{
			p = T.init;
			p += 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(Point p)
		{
			p.x = 1;
			p.x += 1;
			p.x++;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int[] p)
		{
			p[0] = 1;
			p[0] += 1;
			p[1 .. 2] = 3;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int* p)
		{
			*p = 1;
			*p += 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			int local;
			local = p;
			local += p;
			local++;
			int other = p;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int test(int p)
		{
			int y = p + 1;
			y = p;
			return p == 1 ? y : p;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(Range p)
		{
			p.popFront();
			p.reset();
			p.next++;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int[] items)
		{
			foreach (ref p; items)
			{
				p = 0;
				p++;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			static if (p == 1)
			{
				enum answer = p;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void first(int p) {}

		void second()
		{
			int p;
			p = 1;
		}

		void third(ref int p)
		{
			p = 1;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			auto lambda = (int a) { a = 1; }; /+
			                        ^ [warn]: Parameter `a` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			auto lambda = (int a) { a = 1; }; /+
			                        ^ [warn]: Parameter `a` is reassigned; use a local variable instead. +/
			p = 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			void inner(int q)
			{
				q = 1; /+
				^ [warn]: Parameter `q` is reassigned; use a local variable instead. +/
			}
			p = 2; /+
			^ [warn]: Parameter `p` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			void inner(ref int q)
			{
				q = 1;
				p = 2;
			}
			auto lambda = () { p = 3; };
			auto arrow = () => p = 4;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int p)
		{
			auto lambda = (ref int a) { a = 1; };
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Counter
		{
			int count;

			void add(int amount)
			{
				amount = amount + count; /+
				^^^^^^ [warn]: Parameter `amount` is reassigned; use a local variable instead. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int limit, int[] items)
		{
			if (limit > 0)
			{
				foreach (item; items)
				{
					limit--; /+
					^^^^^ [warn]: Parameter `limit` is reassigned; use a local variable instead. +/
				}
			}
			while (limit < 10)
			{
				limit += 1; /+
				^^^^^ [warn]: Parameter `limit` is reassigned; use a local variable instead. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int first, int second)
		{
			first = second; /+
			^^^^^ [warn]: Parameter `first` is reassigned; use a local variable instead. +/
			second = first; /+
			^^^^^^ [warn]: Parameter `second` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void increment(T)(T value)
		{
			++value; /+
			  ^^^^^ [warn]: Parameter `value` is reassigned; use a local variable instead. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Counter
		{
			this(int start)
			{
				++start; /+
				  ^^^^^ [warn]: Parameter `start` is reassigned; use a local variable instead. +/
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void keep(T)(ref T value)
		{
			++value;
		}
		struct Holder
		{
			this(ref int start)
			{
				++start;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int n)
		{
			struct Inner
			{
				int n;
				this(int v)
				{
					n = v;
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(int n)
		{
			struct Inner
			{
				int n;
				~this()
				{
					n = 0;
				}
			}
			class Other
			{
				int n;
				this()
				{
					n = 0;
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void f(int n)
		{
			struct Local(T) { int n; ~this() { n = 0; } }
			Local!int value;
		}
	}c, sac);
}
