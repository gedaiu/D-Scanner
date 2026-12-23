//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.builtin_property_names;

import std.meta : AliasSeq;
import dscanner.analysis.base;

/// Flags aggregate members that shadow built-in properties such as `init`, `sizeof` and `mangleof`.

extern(C++) final class BuiltinPropertyNameCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"builtin_property_names_check";

	extern(D) this(string fileName)
	{
		super(fileName);
	}

	static foreach (NodeType; AliasSeq!(
		AST.StructDeclaration, AST.ClassDeclaration, AST.InterfaceDeclaration, AST.UnionDeclaration))
	{
		override void visit(NodeType n)
		{
			inAggregate++;
			super.visit(n);
			inAggregate--;
		}
	}

	override void visit(AST.VarDeclaration vd)
	{
		checkPropertyName(vd);
	}

	override void visit(AST.FuncDeclaration fd)
	{
		checkPropertyName(fd);
	}

	override void visit(AST.AliasDeclaration ad)
	{
		checkPropertyName(ad);
	}

	override void visit(AST.TemplateDeclaration td)
	{
		checkPropertyName(td);
	}

	private void checkPropertyName(AST.Dsymbol declaration)
	{
		if (!inAggregate || !BuiltinProperty.isBuiltinProperty(declaration.ident.toString()))
		{
			return;
		}

		addErrorMessage(nameRange(declaration), KEY,
			BuiltinProperty.generateErrorMessage(declaration.ident.toString()));
	}

private:
	enum string KEY = "dscanner.confusing.builtin_property_names";

	enum string[] BuiltinProperties = ["init", "sizeof", "mangleof", "alignof", "stringof"];
	public int inAggregate;

	extern (D) static struct BuiltinProperty
	{
		static string generateErrorMessage(const(char)[] name)
		{
			import std.string : format;

			return format("Avoid naming members '%s'. This can"
					~ " confuse code that depends on the '.%s' property of a type.", name, name);
		}

		static bool isBuiltinProperty(const(char)[] name)
		{
			import std.algorithm : canFind;

			return BuiltinProperties.canFind(name);
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.stdio : stderr;
	import std.format : format;



	StaticAnalysisConfig sac = disabledConfig();
	sac.builtin_property_names_check = Check.enabled;
	enum expectedMessage = "Avoid naming members 'init'. This can confuse code that depends on the "
		~ "'.init' property of a type.";

	assertAnalyzerWarnings(q{
class SomeClass
{
	void init(); /+
	     ^^^^ [warn]: %s +/
	int init; /+
	    ^^^^ [warn]: %s +/
	auto init = 10; /+
	     ^^^^ [warn]: %s +/
}
	}c.format(
		expectedMessage,
		expectedMessage,
		expectedMessage,
	), sac);

	// aliases and templates are members too
	enum expectedStringofMessage = "Avoid naming members 'stringof'. This can confuse code that depends "
		~ "on the '.stringof' property of a type.";

	assertAnalyzerWarnings(q{
struct S
{
	alias init = int; /+
	      ^^^^ [warn]: %s +/
	template init() {} /+
	         ^^^^ [warn]: %s +/
	alias stringof = int; /+
	      ^^^^^^^^ [warn]: %s +/
}
	}c.format(
		expectedMessage,
		expectedMessage,
		expectedStringofMessage,
	), sac);

	stderr.writeln("Unittest for BuiltinPropertyNamesCheck passed.");
}
