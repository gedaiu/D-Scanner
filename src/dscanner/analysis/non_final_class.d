module dscanner.analysis.non_final_class;

import dscanner.analysis.base;
import dmd.astenums : STC;

/// Checks for classes that are neither `final` nor `abstract` and are not extended in their module
extern (C++) class NonFinalClassCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"non_final_class_check";

	enum string KEY = "dscanner.performance.non_final_class";
	enum string MESSAGE = "Class `%s` is not final, so its methods are virtual and cannot be inlined; mark it `final`, or `abstract` if it is meant to be extended.";

	private struct Candidate
	{
		string name;
		size_t offset;
	}

	private int sealedDepth;
	private Candidate[] candidates;
	private string[] extendedClasses;

	extern (D) this(string fileName, bool skipTests = false, string extensibleClasses = "")
	{
		import std.algorithm.iteration : filter, map, splitter;
		import std.array : array;
		import std.string : strip;

		super(fileName, skipTests);
		extendedClasses = extensibleClasses.splitter(',').map!(name => name.strip.idup)
			.filter!(name => name.length > 0).array;
	}

	override void visit(AST.Module module_)
	{
		import std.algorithm.searching : canFind;
		import std.format : format;

		super.visit(module_);

		foreach (candidate; candidates)
		{
			if (extendedClasses.canFind(candidate.name))
			{
				continue;
			}

			addErrorMessage([candidate.offset, candidate.offset + candidate.name.length], KEY,
				MESSAGE.format(candidate.name));
		}
	}

	override void visit(AST.StorageClassDeclaration section)
	{
		const isSealed = (section.stc & (STC.final_ | STC.abstract_)) != 0;
		sealedDepth += isSealed;
		super.visit(section);
		sealedDepth -= isSealed;
	}

	override void visit(AST.ClassDeclaration class_)
	{
		foreach (base; class_.baseclasses ? (*class_.baseclasses)[] : null)
		{
			extendedClasses ~= baseName(base.type.toString().idup);
		}

		const isNamed = !class_.isAnonymous() && class_.ident !is null;

		if (sealedDepth == 0 && isNamed)
		{
			import dscanner.analysis.source_range : findIdentifier;

			const name = class_.ident.toString().idup;
			candidates ~= Candidate(name, findIdentifier(source, class_.loc.fileOffset, name).start);
		}

		const outerDepth = sealedDepth;
		sealedDepth = 0;
		super.visit(class_);
		sealedDepth = outerDepth;
	}

	/// A class template's eponymous class is otherwise walked without passing through `visit(ClassDeclaration)`
	override void visit(AST.TemplateDeclaration template_)
	{
		const isEponymous = template_.members !is null && template_.members.length == 1;
		auto class_ = isEponymous ? (*template_.members)[0].isClassDeclaration() : null;

		if (class_ is null || class_.ident != template_.ident)
		{
			return super.visit(template_);
		}

		visit(class_);
	}

	/// The class name of a base type written as `pkg.Name!(T)`
	extern (D) private static string baseName(string type)
	{
		import std.string : indexOf, lastIndexOf;

		const templateStart = type.indexOf('!');
		const name = templateStart < 0 ? type : type[0 .. templateStart];
		return name[name.lastIndexOf('.') + 1 .. $];
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.non_final_class_check = Check.enabled;
	sac.non_final_class_extensible = "Extensible, Unused";

	assertAnalyzerWarnings(q{
		class Open {} /+
		      ^^^^ [warn]: Class `Open` is not final, so its methods are virtual and cannot be inlined; mark it `final`, or `abstract` if it is meant to be extended. +/

		final class Sealed {}

		abstract class Shape {}

		class Base {}

		final class Derived : Base {}

		class Generic(T) {} /+
		      ^^^^^^^ [warn]: Class `Generic` is not final, so its methods are virtual and cannot be inlined; mark it `final`, or `abstract` if it is meant to be extended. +/

		class Extensible {}

		final class Outer
		{
			class Inner {} /+
			      ^^^^^ [warn]: Class `Inner` is not final, so its methods are virtual and cannot be inlined; mark it `final`, or `abstract` if it is meant to be extended. +/
		}
	}c, sac);
}
