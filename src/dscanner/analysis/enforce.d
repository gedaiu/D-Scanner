module dscanner.analysis.enforce;

import dscanner.analysis.base;
import dscanner.analysis.source_range : balancedEnd, findToken, tokensFrom;
import dmd.tokens : TOK;
import std.format : format;

/// Checks for `if` statements without `else` whose only statement throws a new exception
extern (C++) class EnforceCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"enforce_check";

	enum string KEY = "dscanner.style.enforce";
	enum string MESSAGE = "if-throw can be replaced with enforce.";
	enum string FIX_NAME = "Use enforce";

	private bool isImportScheduled;

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.IfStatement stmt)
	{
		auto thrown = soleThrow(stmt.ifbody);
		const throwsNewException = stmt.elsebody is null
			&& stmt.param is null
			&& thrown !is null
			&& (thrown.exp.isNewExp() !is null || thrown.exp.isNewAnonClassExp() !is null);

		if (throwsNewException)
		{
			addErrorMessage([stmt.loc.fileOffset, stmt.loc.fileOffset + "if".length], KEY, MESSAGE,
				enforceFix(stmt, thrown.exp.isNewExp()));
		}

		super.visit(stmt);
	}

	/// `if (cond) throw new E(msg);` as `enforce!E(!cond, msg);`, when that keeps the behavior and comments
	extern (D) private AutoFix[] enforceFix(AST.IfStatement stmt, AST.NewExp created)
	{
		import std.string : strip;

		const hasOneArgument = created !is null && created.thisexp is null && created.arguments !is null
			&& created.arguments.length == 1 && (created.names is null || (*created.names)[0].name is null);

		if (!hasOneArgument)
		{
			return null;
		}

		const conditionOpen = findToken(source, stmt.loc.fileOffset, TOK.leftParenthesis);
		const conditionEnd = balancedEnd(source, conditionOpen.start, conditionOpen.start);
		const statementEnd = endOfBody(conditionEnd);
		const argumentsOpen = findToken(source, created.loc.fileOffset, TOK.leftParenthesis);

		if (hasComment(stmt.loc.fileOffset, statementEnd) || argumentsOpen.start >= statementEnd)
		{
			return null;
		}

		const newKeyword = findToken(source, created.loc.fileOffset, TOK.new_);
		const exceptionType = source[newKeyword.end .. argumentsOpen.start].strip;
		const message = source[argumentsOpen.end .. balancedEnd(source, argumentsOpen.start, argumentsOpen.start) - 1]
			.strip;
		const condition = source[conditionOpen.end .. conditionEnd - 1].strip;

		const call = format!"%s(%s, %s);"(enforceName(exceptionType), negated(stmt.condition, condition), message);
		auto replacements = [AutoFix.replacement(stmt.loc.fileOffset, statementEnd, call, FIX_NAME)];
		auto importFix = enforceImport();
		return [importFix.length ? replacements[0].concat(importFix[0]) : replacements[0]];
	}

	extern (D) private size_t endOfBody(size_t conditionEnd)
	{
		auto next = tokensFrom(source, conditionEnd).front;

		if (next.value == TOK.leftCurly)
		{
			return balancedEnd(source, next.start, next.start);
		}

		return findToken(source, conditionEnd, TOK.semicolon).end;
	}

	extern (D) private bool hasComment(size_t start, size_t end)
	{
		import std.algorithm.searching : any;
		import std.algorithm.iteration : filter;

		return tokensFrom(source, start, true)
			.filter!(token => token.start < end)
			.any!(token => token.value == TOK.comment || token.start >= end);
	}

	/// The fix adding `import std.exception : enforce;`, once per module, when nothing imports it yet
	extern (D) private AutoFix[] enforceImport()
	{
		import std.regex : matchAll, matchFirst, regex;

		if (isImportScheduled || matchFirst(source, regex(`std\.exception\s*[;,]|std\.exception\s*:[^;]*\benforce\b`)))
		{
			return null;
		}

		isImportScheduled = true;

		size_t insertAt;

		foreach (topLevelImport; matchAll(source, regex(`(?m)^(?:public\s+|static\s+)?import\b[^;]*;[^\n]*\n`)))
		{
			insertAt = topLevelImport.pre.length + topLevelImport.hit.length;
		}

		if (insertAt == 0)
		{
			auto moduleDeclaration = matchFirst(source, regex(`(?m)^module\b[^;]*;[^\n]*\n`));
			insertAt = moduleDeclaration ? moduleDeclaration.pre.length + moduleDeclaration.hit.length : 0;
		}

		return [AutoFix.insertionAt(insertAt, "import std.exception : enforce;\n", FIX_NAME)];
	}

	/// The condition under which the code keeps going: `!x` loses its `!`, `==` and `is` flip
	extern (D) private const(char)[] negated(AST.Expression condition, const(char)[] text)
	{
		import std.algorithm.searching : startsWith;
		import std.string : strip;

		const operatorStart = condition.loc.fileOffset - (text.ptr - source.ptr);
		const isInside = operatorStart < text.length;

		if (condition.isNotExp() && text.startsWith("!"))
		{
			return text[1 .. $].strip;
		}

		if (isInside && (condition.isEqualExp() || condition.isIdentityExp()))
		{
			const operator = text[operatorStart .. $];
			const before = text[0 .. operatorStart];

			if (operator.startsWith("=="))
			{
				return before ~ "!=" ~ operator[2 .. $];
			}

			if (operator.startsWith("!="))
			{
				return before ~ "==" ~ operator[2 .. $];
			}

			if (operator.startsWith("!is"))
			{
				return before ~ "is" ~ operator[3 .. $];
			}

			if (operator.startsWith("is"))
			{
				return before ~ "!is" ~ operator[2 .. $];
			}
		}

		const isSimple = condition.isIdentifierExp() || condition.isCallExp() || condition.isDotIdExp()
			|| condition.isIndexExp() || condition.isDotTemplateInstanceExp() || condition.isThisExp();
		return isSimple ? "!" ~ text : "!(" ~ text ~ ")";
	}

	extern (D) private static string enforceName(const(char)[] exceptionType)
	{
		import std.algorithm.searching : all;
		import std.ascii : isAlphaNum;

		if (exceptionType == "Exception")
		{
			return "enforce";
		}

		const isPlainName = exceptionType.all!(character => character.isAlphaNum || character == '_');
		return isPlainName ? ("enforce!" ~ exceptionType).idup : ("enforce!(" ~ exceptionType ~ ")").idup;
	}

	private AST.ThrowStatement soleThrow(AST.Statement body)
	{
		if (auto scoped = body.isScopeStatement())
		{
			return soleThrow(scoped.statement);
		}

		if (auto compound = body.isCompoundStatement())
		{
			return compound.statements.length == 1 ? soleThrow(compound.statements[0]) : null;
		}

		return body.isThrowStatement();
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.enforce_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			if (!x) throw new Exception("m"); /+
			^^ [warn]: if-throw can be replaced with enforce. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (!x) throw e;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (!x) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
			{
				throw new Exception("m");
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (!x)
			{
				log("failing");
				throw new Exception("m");
			}
			if (!y)
			{
				throw new Exception("m");
				log("unreachable");
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x) throw new Exception("m");
			else y();
			if (a) { throw new Exception("m"); } else { b(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) throw new Exception("m");
			else if (b) /+
			     ^^ [warn]: if-throw can be replaced with enforce. +/
				throw new Exception("m");
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			try { work(); }
			catch (Exception e)
			{
				throw e;
			}
			try { work(); }
			catch (Exception e)
			{
				if (cond) throw e;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x)
			{
				foreach (item; items)
					throw new Exception("m");
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			static if (x) throw new Exception("m");
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int test()
		{
			if (x) return 1;
			if (y) assert(0);
			if (z) { return 2; }
			return 0;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x)
			{
			case 1:
				throw new Exception("m");
			default:
				break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test() nothrow
		{
			if (x) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
				throw new Error("m");
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (ready) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
				throw new MyException("m", 42);
			if (!ready) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
				throw new Exception;
			if (!ready) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
				throw new Exception();
		}

		class C
		{
			void method()
			{
				if (!ready) /+
				^^ [warn]: if-throw can be replaced with enforce. +/
					throw new Exception("m");
			}
		}

		auto lambda = () { if (!ready) throw new Exception("m"); }; /+
		                   ^^ [warn]: if-throw can be replaced with enforce. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(Exception e)
		{
			if (auto cause = e.next) throw new Exception(cause.msg);
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(bool ok)
		{
			if (!ok) /+
			^^ [warn]: if-throw can be replaced with enforce. +/
				throw new class Exception { this() { super("bad"); } };
		}
	}c, sac);
}

version (unittest)
{
	private string fixed(string code)
	{
		import dscanner.analysis.config : Check, disabledConfig;
		import dscanner.analysis.helpers : withSingleFixesApplied;

		auto config = disabledConfig();
		config.enforce_check = Check.enabled;
		return withSingleFixesApplied(code, config);
	}

	private enum imported = "import std.exception;\n";
}

unittest
{
	assert(fixed(imported ~ "void f() { if (ready) throw new MyException(\"m\", 42); }")
		== imported ~ "void f() { if (ready) throw new MyException(\"m\", 42); }");
	assert(fixed(imported ~ "void f() { if (ready) throw new Exception(); }")
		== imported ~ "void f() { if (ready) throw new Exception(); }");
	assert(fixed(imported ~ "void f() { if (ready) { // why\n throw new Exception(\"m\"); } }")
		== imported ~ "void f() { if (ready) { // why\n throw new Exception(\"m\"); } }");
}

unittest
{
	assert(fixed(imported ~ "void f() { if (!ready) throw new Exception(\"m\"); }")
		== imported ~ "void f() { enforce(ready, \"m\"); }");
	assert(fixed(imported ~ "void f() {\n\tif (a == b)\n\t{\n\t\tthrow new MyError(\"m\");\n\t}\n}")
		== imported ~ "void f() {\n\tenforce!MyError(a != b, \"m\");\n}");
	assert(fixed(imported ~ "void f() { if (p is null) throw new MyError(\"m\"); }")
		== imported ~ "void f() { enforce!MyError(p !is null, \"m\"); }");
	assert(fixed(imported ~ "void f() { if (p !is null) throw new MyError(\"m\"); }")
		== imported ~ "void f() { enforce!MyError(p is null, \"m\"); }");
	assert(fixed(imported ~ "void f() { if (a < b) throw new MyError(\"m\"); }")
		== imported ~ "void f() { enforce!MyError(!(a < b), \"m\"); }");
	assert(fixed(imported ~ "void f() { if (list.empty) throw new MyError(\"m\"); }")
		== imported ~ "void f() { enforce!MyError(!list.empty, \"m\"); }");
	assert(fixed(imported ~ "void f() { if (bad) throw new errors.MyError(\"m\"); }")
		== imported ~ "void f() { enforce!(errors.MyError)(!bad, \"m\"); }");

	assert(fixed("module m;\nimport std.stdio;\nvoid f() { if (a) throw new Exception(\"x\"); if (b) throw new Exception(\"y\"); }\n")
		== "module m;\nimport std.stdio;\nimport std.exception : enforce;\nvoid f() { enforce(!a, \"x\"); enforce(!b, \"y\"); }\n");
}

