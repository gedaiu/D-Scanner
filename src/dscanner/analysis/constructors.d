module dscanner.analysis.constructors;

import std.stdio;
import dscanner.analysis.base;
import dscanner.analysis.source_range : extentOf;
import dscanner.analysis.helpers;

/// Finds constructors whose default arguments conflict with a zero-argument overload.
extern(C++) final class ConstructorCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"constructor_check";

	extern(D) this(string fileName)
	{
		super(fileName);
	}

	override void visit(AST.ClassDeclaration d)
	{

		if (d.members is null)
		{
			return;
		}

		AST.CtorDeclaration zeroArgConstructor, defaultArgConstructor;
		void recordConstructor(AST.Dsymbol member)
		{

			auto constructor = member.isCtorDeclaration();
			auto functionType = constructor ? constructor.type.isTypeFunction() : null;

			if (functionType is null)
			{
				return;
			}

			auto parameters = functionType.parameterList.parameters;

			if (parameters.length == 0)
			{
				zeroArgConstructor = constructor;
				return;
			}

			foreach (parameter; (*parameters)[])
			{
				if (parameter.defaultArg is null)
				{
					return;
				}
			}

			defaultArgConstructor = constructor;
		}

		foreach (member; *d.members)
		{
			recordConstructor(member);
			member.accept(this);
		}

		if (zeroArgConstructor && defaultArgConstructor)
		{
			addErrorMessage(nameRange(d), KEY, MESSAGE, [
				diagnosticAt(constructorRange(zeroArgConstructor), "zero-argument constructor defined here"),
				diagnosticAt(constructorRange(defaultArgConstructor), "default argument constructor defined here"),
			]);
		}
	}

	extern (D) private size_t[2] constructorRange(AST.CtorDeclaration constructor)
	{
		return [constructor.loc.fileOffset, constructor.endloc.fileOffset + 1];
	}

	override void visit(AST.StructDeclaration d)
	{
		import std.string : stripRight;

		if (d.members is null)
		{
			return;
		}

		void checkDefaultArgument(AST.Dsymbol member)
		{
			auto constructor = member.isCtorDeclaration();
			auto functionType = constructor ? constructor.type.isTypeFunction() : null;
			auto parameters = functionType ? functionType.parameterList.parameters : null;

			if (parameters is null || parameters.length != 1)
			{
				return;
			}

			auto argument = (*parameters)[0].defaultArg;

			if (argument is null)
			{
				return;
			}

			// The range starts at the equals sign before the default value.
			const valueRange = extentOf(source, argument);
			const assignOffset = cast(ptrdiff_t) source[0 .. valueRange[0]].stripRight.length - 1;
			addErrorMessage([assignOffset, valueRange[1]], STRUCT_KEY, STRUCT_MESSAGE);
		}

		foreach (member; *d.members)
		{
			checkDefaultArgument(member);
			member.accept(this);
		}
	}

private:
	enum STRUCT_MESSAGE = "This struct constructor can never be called with its default argument.";
	enum STRUCT_KEY = "dscanner.confusing.struct_constructor_default_args";
	enum MESSAGE = "This class has a zero-argument constructor as well as a"
					~ " constructor with default arguments. This can be confusing.";
	enum KEY = "dscanner.confusing.constructor_args";
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	StaticAnalysisConfig sac = disabledConfig();
	sac.constructor_check = Check.enabled;
	assertAnalyzerWarningsDMD(q{
		class Cat /+
		      ^^^ [warn]: %s +/
		{
			this() {}
			this(string name = "kittie") {}
		}

		class Cat /+
		      ^^^ [warn]: %s +/
		{
			this() {}
			this(string name = "kittie", int x = 2) {}
		}

		class Cat
		{
			this() {}
			this(string name = "kittie", int x) {}
		}

		struct Dog
		{
			this() {}
			this(string name = "doggie") {} /+
			                 ^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		ConstructorCheck!ASTCodegen.MESSAGE,
		ConstructorCheck!ASTCodegen.MESSAGE,
		ConstructorCheck!ASTCodegen.STRUCT_MESSAGE,
	), sac);

	stderr.writeln("Unittest for ConstructorCheck passed.");
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.rundmd : analyzeDmd, parseDmdModule;
	import dscanner.utils : getModuleName;
	import std.array : array;
	import std.file : remove, write;
	import std.typecons : tuple;

	StaticAnalysisConfig sac = disabledConfig();
	sac.constructor_check = Check.enabled;

	enum fileName = "constructor_supplemental_test.d";
	enum code = "class Cat\n{\n\tthis() {}\n\tthis(string name = \"kittie\") {}\n}\n";
	write(fileName, code);
	scope (exit)
		remove(fileName);

	auto m = parseDmdModule(fileName, code);
	auto messages = analyzeDmd(fileName, m, getModuleName(m.md), sac)[].array;

	assert(messages.length == 1);
	auto locations = messages[0].supplemental;
	assert(locations.length == 2);
	assert([tuple(locations[0].startLine, locations[0].message), tuple(locations[1].startLine, locations[1].message)]
		== [tuple(3, "zero-argument constructor defined here"), tuple(4, "default argument constructor defined here")]);
}
