module dscanner.analysis.param_mutation;

import dscanner.analysis.base;
import dmd.identifier : Identifier;

/// Checks for reassignment of by-value function parameters
extern (C++) class ParamMutationCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"param_mutation_check";

	enum string KEY = "dscanner.style.param_mutation";

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	private Identifier[] parameterNames;

	override void visit(AST.FuncDeclaration func)
	{
		auto outerParameterNames = parameterNames;
		parameterNames = byValueParameterNames(func);
		super.visit(func);
		parameterNames = outerParameterNames;
	}

	override void visit(AST.FuncLiteralDeclaration literal)
	{
		visit(cast(AST.FuncDeclaration) literal);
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
		import std.algorithm.searching : canFind;
		import std.format : format;

		auto identifier = target.isIdentifierExp();
		if (identifier is null || !parameterNames.canFind!"a is b"(identifier.ident))
			return;

		const name = identifier.ident.toString();
		const start = identifier.loc.fileOffset;
		addErrorMessage([start, start + name.length], KEY,
			format!"Parameter `%s` is reassigned; use a local variable instead."(name));
	}

	extern (D) private static Identifier[] byValueParameterNames(AST.FuncDeclaration func)
	{
		import dmd.astenums : STC;
		import std.algorithm.iteration : filter, map;
		import std.array : array;

		enum aliasingStorageClasses = STC.ref_ | STC.out_;

		auto functionType = func.type.isTypeFunction();
		if (functionType is null || functionType.parameterList.parameters is null)
			return [];

		return (*functionType.parameterList.parameters)[]
			.filter!(parameter => !(parameter.storageClass & aliasingStorageClasses))
			.map!(parameter => parameter.ident)
			.filter!(identifier => identifier !is null)
			.array;
	}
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
}
