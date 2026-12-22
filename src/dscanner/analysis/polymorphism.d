module dscanner.analysis.polymorphism;

import dscanner.analysis.base;
import dscanner.analysis.source_range : findToken;
import dmd.tokens : EXP, TOK;
import dmd.visitor;
import dmd.visitor.transitive;
import std.format : format;

private enum string[] tagNames = ["kind", "type", "tag"];

private struct TagAccess
{
	string receiver;
	string field;
}

/// Checks for switch statements and if chains that dispatch on a tag field instead of using polymorphism
extern (C++) class PolymorphismCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"polymorphism_check";

	enum string KEY = "dscanner.style.polymorphism";
	enum string MESSAGE = "Dispatch on `%s`; consider polymorphism instead.";

	immutable int minBranches;
	private string[] ignoredEnums;

	extern (D) this(string fileName, bool skipTests = false, int minBranches = 3, string ignoredEnums = "")
	{
		import std.algorithm.iteration : filter, map, splitter;
		import std.array : array;
		import std.string : strip;

		super(fileName, skipTests);
		this.minBranches = minBranches;
		this.ignoredEnums = ignoredEnums.splitter(',').map!(name => name.strip.idup).filter!(name => name.length > 0)
			.array;
	}

	/// Whether every dispatched value is a member of an enum the project cannot make polymorphic
	extern (D) private bool isIgnoredDispatch(const string[] values)
	{
		import std.algorithm.searching : all, any, canFind, startsWith;

		return ignoredEnums.length > 0 && values.length > 0 && values.all!(value => ignoredEnums
			.any!(name => value.startsWith(name ~ ".") || value.canFind("." ~ name ~ ".")));
	}

	override void visit(AST.SwitchStatement stmt)
	{
		auto cases = new CaseCounter!AST;
		stmt._body.accept(cases);
		const field = tagAccess(stmt.condition).field;

		if (field !is null && cases.count >= minBranches && !isIgnoredDispatch(cases.values))
		{
			const keyword = findToken(source, stmt.loc.fileOffset, TOK.switch_);
			addErrorMessage([keyword.start, keyword.end], KEY, format!MESSAGE(field));
		}

		super.visit(stmt);
	}

	override void visit(AST.IfStatement stmt)
	{
		import std.algorithm.iteration : map;
		import std.algorithm.searching : all, canFind, find;
		import std.array : array;

		auto chain = ifChain(stmt);
		const comparisons = chain.map!(link => comparedTagAccesses(link.condition)).array;
		const values = chain.map!(link => comparedValue(link.condition)).array;

		if (comparisons.length >= minBranches && !isIgnoredDispatch(values))
		{
			auto dispatched = comparisons[0].find!(candidate => comparisons.all!(links => links.canFind(candidate)));

			if (dispatched.length > 0)
			{
				addErrorMessage(
					[stmt.loc.fileOffset, stmt.loc.fileOffset + "if".length],
					KEY, format!MESSAGE(dispatched[0].field));
			}
		}

		visitBranches(stmt);
	}

	extern (D) private AST.IfStatement[] ifChain(AST.IfStatement head)
	{
		AST.IfStatement[] chain;

		for (auto link = head; link !is null; link = link.elsebody is null ? null : link.elsebody.isIfStatement())
		{
			chain ~= link;
		}

		return chain;
	}

	extern (D) private TagAccess[] comparedTagAccesses(AST.Expression condition)
	{
		import std.algorithm.iteration : filter;
		import std.array : array;

		auto equality = condition.isEqualExp();

		if (equality is null || equality.op != EXP.equal)
		{
			return [];
		}

		return [tagAccess(equality.e1), tagAccess(equality.e2)].filter!(access => access.field !is null).array;
	}

	/// The side of an `==` that is not a tag access, as source-like text
	extern (D) private string comparedValue(AST.Expression condition)
	{
		import std.string : fromStringz;

		auto equality = condition.isEqualExp();

		if (equality is null)
		{
			return null;
		}

		auto value = tagAccess(equality.e1).field is null ? equality.e1 : equality.e2;
		return fromStringz(value.toChars()).idup;
	}

	extern (D) private void visitBranches(AST.IfStatement stmt)
	{
		stmt.condition.accept(this);
		stmt.ifbody.accept(this);

		if (stmt.elsebody is null)
		{
			return;
		}

		auto elseIf = stmt.elsebody.isIfStatement();

		if (elseIf is null)
		{
			stmt.elsebody.accept(this);
		}
		else
			visitBranches(elseIf);
	}

	extern (D) private TagAccess tagAccess(AST.Expression expression)
	{
		import std.algorithm.searching : canFind;
		import std.string : fromStringz;

		auto member = expression.isDotIdExp();

		if (member is null || !tagNames.canFind(member.ident.toString()))
		{
			return TagAccess();
		}

		return TagAccess(fromStringz(member.e1.toChars()).idup, member.ident.toString().idup);
	}
}

extern (C++) private class CaseCounter(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	int count;
	string[] values;

	override void visit(AST.CaseStatement stmt)
	{
		import std.string : fromStringz;

		count++;
		values ~= fromStringz(stmt.exp.toChars()).idup;
		super.visit(stmt);
	}

	override void visit(AST.CaseRangeStatement stmt)
	{
		import std.string : fromStringz;

		count++;
		values ~= fromStringz(stmt.first.toChars()).idup;
		super.visit(stmt);
	}

	override void visit(AST.SwitchStatement)
	{
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.polymorphism_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x.kind) /+
			^^^^^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
			{
			case A: break;
			case B: break;
			case C: break;
			default: break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (kind)
			{
			case A: break;
			case B: break;
			case C: break;
			default: break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x.count)
			{
			case A: break;
			case B: break;
			case C: break;
			default: break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x.kind)
			{
			case A: break;
			case B: break;
			default: break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			final switch (x.kind)
			{
			case A: break;
			case B: break;
			}
		}
	}c, sac);

	// a call is not a field read, so it is not treated as a tag
	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x.kind())
			{
			case A: break;
			case B: break;
			case C: break;
			default: break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x.kinds)
			{
			case A: break;
			case B: break;
			case C: break;
			}
			switch (x.kindOf)
			{
			case A: break;
			case B: break;
			case C: break;
			}
		}
	}c, sac);

	StaticAnalysisConfig minimumFive = disabledConfig();
	minimumFive.polymorphism_check = Check.enabled;
	minimumFive.min_polymorphism_branches = 5;

	StaticAnalysisConfig minimumTwo = disabledConfig();
	minimumTwo.polymorphism_check = Check.enabled;
	minimumTwo.min_polymorphism_branches = 2;

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x.kind)
			{
			case A: break;
			case B: break;
			case C: break;
			case D: break;
			default: break;
			}
		}
	}c, minimumFive);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x.kind) /+
			^^^^^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
			{
			case A: break;
			case B: break;
			}
		}
	}c, minimumTwo);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (this.type) /+
			^^^^^^ [warn]: Dispatch on `type`; consider polymorphism instead. +/
			{
			case A: break;
			case B: break;
			case C: break;
			}
			switch (a.b.tag) /+
			^^^^^^ [warn]: Dispatch on `tag`; consider polymorphism instead. +/
			{
			case A: break;
			case B: break;
			case C: break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x.kind) /+
			^^^^^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
			{
			case A, B: break;
			case C: break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x.kind == A) {} /+
			^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
			else if (x.kind == B) {}
			else if (x.kind == C) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a) {}
			else if (b) {}
			else if (c) {}
			if (d) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x.kind == A) {}
			else if (x.kind < B) {}
			else if (x.kind == C) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x.kind == A) {}
			else if (x.type == B) {}
			else if (x.kind == C) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a.kind == A) {}
			else if (b.kind == B) {}
			else if (a.kind == C) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x.kind != A) {}
			else if (x.kind != B) {}
			else if (x.kind != C) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x.kind == A) {}
			else if (x.kind == B) {}
			if (x.kind == C) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			static if (x.kind == A) {}
			else static if (x.kind == B) {}
			else static if (x.kind == C) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x.kinds == A) {}
			else if (x.kinds == B) {}
			else if (x.kinds == C) {}
			if (x.kindOf == A) {}
			else if (x.kindOf == B) {}
			else if (x.kindOf == C) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x.kind == A) {}
			else if (x.kind == B) {}
			else if (x.kind == C) {}
			else if (x.kind == D) {}
		}
	}c, minimumFive);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x.type == A) {} /+
			^^ [warn]: Dispatch on `type`; consider polymorphism instead. +/
			else if (x.type == B) {}
		}
	}c, minimumTwo);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (this.tag == A) {} /+
			^^ [warn]: Dispatch on `tag`; consider polymorphism instead. +/
			else if (this.tag == B) {}
			else if (this.tag == C) {}
			else {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (a.b.kind == A) {} /+
			^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
			else if (a.b.kind == B) {}
			else if (a.b.kind == C) {}
			else if (a.b.kind == D) {}
			else if (a.b.kind == E) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x.kind == A) {}
			else if (x.kind == B) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (x.kind == A) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (ready) {}
			else if (x.kind == A) {}
			else if (x.kind == B) {}
			else if (x.kind == C) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			if (ready)
			{
				if (x.kind == A) {} /+
				^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
				else if (x.kind == B) {}
				else if (x.kind == C) {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x.kind)
			{
			case A, B: break;
			default: break;
			}
			switch (x.kind)
			{
			case A:
				switch (y.kind) /+
				^^^^^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
				{
				case A: break;
				case B: break;
				case C: break;
				}
				break;
			case B: break;
			default: break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct S { int kind; }
		void test(S x)
		{
			if (1 == x.kind) {} /+
			^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
			else if (2 == x.kind) {}
			else if (3 == x.kind) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test()
		{
			switch (x.kind) /+
			^^^^^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
			{
			case 1: .. case 3: break;
			case 4: break;
			case 5: break;
			default: break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void test(K v)
		{
			final switch (v.kind) /+
			      ^^^^^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
			{
			case K.a: break;
			case K.b: break;
			case K.c: break;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct S { int kind; }
		void f(S x, S y)
		{
			if (y.kind == x.kind) {} /+
			^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
			else if (x.kind == 1) {}
			else if (x.kind == 2) {}
		}
	}c, sac);
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.polymorphism_check = Check.enabled;
	sac.polymorphism_ignored_enums = " Json.Type, Bson.Type ";

	assertAnalyzerWarnings(q{
		void f(Json value)
		{
			switch (value.type)
			{
			case Json.Type.object: break;
			case Json.Type.array: break;
			case Json.Type.string: break;
			default: break;
			}

			if (value.type == Bson.Type.null_) {}
			else if (value.type == Bson.Type.object) {}
			else if (value.type == vibe.data.bson.Bson.Type.array) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void f(Shape shape)
		{
			switch (shape.kind) /+
			^^^^^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
			{
			case Json.Type.object: break;
			case Kind.circle: break;
			case Kind.square: break;
			default: break;
			}

			if (shape.type == Kind.circle) {} /+
			^^ [warn]: Dispatch on `type`; consider polymorphism instead. +/
			else if (shape.type == Kind.square) {}
			else if (shape.type == Kind.line) {}
		}
	}c, sac);
}

