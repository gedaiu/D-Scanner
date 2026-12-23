// Distributed under the Boost Software License, Version 1.0.
//	  (See accompanying file LICENSE_1_0.txt or copy at
//			http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.if_constraints_indent;

import dscanner.analysis.base;
import dscanner.analysis.source_range : FileTokens, lexFileTokens;
import dmd.tokens : Token, TOK;

/// Checks that template constraints align with their declarations.
extern (C++) final class IfConstraintsIndentCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"if_constraints_indent";

	private enum string KEY = "dscanner.style.if_constraints_indent";
	private enum string MSG = "If constraints should have the same indentation as the function";

	ConstraintTokens fileTokens;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
		fileTokens = ConstraintTokens(lexFileTokens(fileName, FileTokens.syntaxWithEnd));
	}

	override void visit(AST.TemplateDeclaration templateDecl)
	{
		import std.range : front;

		super.visit(templateDecl);

		if (templateDecl.constraint is null || templateDecl.members is null)
		{
			return;
		}

		auto constraint = templateDecl.constraint;
		const constraintToken = fileTokens.precedingConstraint(constraint.loc.fileOffset);
		const firstTemplateToken = fileTokens.firstTokenOnLine(templateDecl.loc.linnum);

		if (firstTemplateToken.loc.linnum == constraintToken.loc.linnum
			|| firstTemplateToken.loc.charnum != constraintToken.loc.charnum)
		{
			import std.string : lastIndexOf;

			import std.string : strip;

			// an `if` starting its own line is reported from the indentation before it
			const ifStart = constraintToken.loc.fileOffset;
			const lineStart = source[0 .. ifStart].lastIndexOf('\n') + 1;
			const startsLine = source[lineStart .. ifStart].strip.length == 0;
			const start = startsLine && ifStart > lineStart ? ifStart - 1 : ifStart;
			addErrorMessage([start, ifStart + "if".length], KEY, MSG);
		}
	}

}

private struct ConstraintTokens
{
	Token[] tokens;

	Token precedingConstraint(size_t offset)
	{
		foreach_reverse (token; tokens)
		{
			if (token.loc.fileOffset <= offset && token.value == TOK.if_)
			{
				return token;
			}
		}

		assert(0, "missing constraint token");
	}

	Token firstTokenOnLine(uint line)
	{
		foreach (token; tokens)
		{
			if (token.loc.linnum == line && token.value != TOK.whitespace)
			{
				return token;
			}
		}

		assert(0, "missing declaration token");
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;
	import std.format : format;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.if_constraints_indent = Check.enabled;
	enum MSG = "If constraints should have the same indentation as the function";

	assertAnalyzerWarningsDMD(q{
void foo(R)(R r)
if (R == null)
{}

void foo(R)(R r)
	if (R == null) /+
^^^ [warn]: %s +/
{}
	}c.format(MSG), sac);

	assertAnalyzerWarningsDMD(q{
	void foo(R)(R r)
	if (R == null)
	{}

	void foo(R)(R r)
if (R == null) /+
^^ [warn]: %s +/
	{}

	void foo(R)(R r)
		if (R == null) /+
	^^^ [warn]: %s +/
	{}
	}c.format(MSG, MSG), sac);

	assertAnalyzerWarningsDMD(q{
	struct Foo(R)
	if (R == null)
	{}

	struct Foo(R)
if (R == null) /+
^^ [warn]: %s +/
	{}

	struct Foo(R)
		if (R == null) /+
	^^^ [warn]: %s +/
	{}
	}c.format(MSG, MSG), sac);

	// test example from Phobos
	assertAnalyzerWarningsDMD(q{
Num abs(Num)(Num x) @safe pure nothrow
if (is(typeof(Num.init >= 0)) && is(typeof(-Num.init)) &&
	!(is(Num* : const(ifloat*)) || is(Num* : const(idouble*))
	|| is(Num* : const(ireal*))))
{
	static if (isFloatingPoint!(Num))
		return fabs(x);
	else
		return x >= 0 ? x : -x;
}
	}, sac);

	// weird constraint formatting
	assertAnalyzerWarningsDMD(q{
	struct Foo(R)
	if
	(R == null)
	{}

	struct Foo(R)
	if
		(R == null)
	{}

	struct Foo(R)
if /+
^^ [warn]: %s +/
	(R == null)
	{}

	struct Foo(R)
	if (
	R == null)
	{}

	struct Foo(R)
	if (
		R == null
	)
	{}

	struct Foo(R)
		if ( /+
	^^^ [warn]: %s +/
		R == null
	) {}
	}c.format(MSG, MSG), sac);

	// constraint on the same line
	assertAnalyzerWarningsDMD(q{
	struct CRC(uint N, ulong P) if (N == 32 || N == 64) /+
	                            ^^ [warn]: %s +/
	{}
	}c.format(MSG), sac);

	assertAnalyzerWarningsDMD(q{
private template sharedToString(alias field)
if (is(typeof(field) == shared))
{
    static immutable sharedToString = typeof(field).stringof;
}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
private union EndianSwapper(T)
if (canSwapEndianness!T)
{
    T value;
}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
void test(alias matchFn)()
{
	auto baz(Cap)(Cap m)
	if (is(Cap == Captures!(Cap.String)))
	{
	    return toUpper(m.hit);
	}
}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
ElementType!(A) pop (A) (ref A a)
if (isDynamicArray!(A) && !isNarrowString!(A) && isMutable!(A) && !is(A == void[]))
{
    auto e = a.back;
    a.popBack();
    return e;
}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
	template HMAC(H)
	if (isDigest!H && hasBlockSize!H)
	{
	    alias HMAC = HMAC!(H, H.blockSize);
	}
	}, sac);

	stderr.writeln("Unittest for IfConstraintsIndentCheck passed.");
}
