//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.style;

import dscanner.analysis.base;
import dmd.astenums : LINK;
import dmd.dsymbol : DSYM;
import dmd.identifier : Identifier;
import dmd.location : Loc;
import std.format : format;
import std.regex;

/// Checks declaration names against D naming conventions.
extern (C++) final class StyleChecker(AST) : BaseAnalyzerDmd
{
	mixin AnalyzerInfo!"style_check";
	alias visit = BaseAnalyzerDmd.visit;

	private enum KEY = "dscanner.suspicious.style_check";
	private enum MSG = "%s name '%s' does not match style guidelines.";

	private enum varFunNameRegex = `^([\p{Ll}_][_\w\d]*|[\p{Lu}\d_]+)$`;
	private enum aggregateNameRegex = `^\p{Lu}[\w\d]*$`;
	const Regex!char moduleNameRegex;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, string moduleNamePattern = `^[\p{Ll}_\d]+$`)
	{
		super(fileName, testCode);
		moduleNameRegex = regex(moduleNamePattern);
	}

	override void visit(AST.Module moduleNode)
	{
		if (shouldIgnoreDecl(moduleNode.userAttribDecl(), KEY))
		{
			return;
		}

		super.visit(moduleNode);

		if (moduleNode.md is null)
		{
			return;
		}

		auto moduleDecl = *moduleNode.md;
		auto moduleName = cast(string) moduleDecl.id.toString();

		if (moduleName.matchFirst(moduleNameRegex).length == 0)
		{
			DeclarationName(this).addError(moduleDecl.loc, "Module/package", moduleName);
		}

		foreach (pkg; moduleDecl.packages)
		{
			auto pkgName = pkg.toString();

			if (pkgName.matchFirst(moduleNameRegex).length == 0)
			{
				DeclarationName(this).addError(moduleDecl.loc, "Module/package", moduleName);
			}
		}
	}

	override void visit(AST.LinkDeclaration linkDeclaration)
	{
		if (linkDeclaration.decl is null)
		{
			return;
		}

		foreach (symbol; *linkDeclaration.decl)
		{
			if (!DeclarationName(this).isWindowsFunctionWithNoBody(symbol, linkDeclaration.linkage))
			{
				symbol.accept(this);
		}
			}
	}

	override void visit(AST.VarDeclaration varDeclaration)
	{
		import dmd.astenums : STC;

		super.visit(varDeclaration);

		if (varDeclaration.storage_class & STC.manifest || varDeclaration.ident is null)
		{
			return;
		}

		auto varName = cast(string) varDeclaration.ident.toString();

		if (varName.matchFirst(varFunNameRegex).length == 0)
		{
			DeclarationName(this).addError(varDeclaration.loc, "Variable", varName);
		}
	}

	mixin visitNode!(AST.ClassDeclaration, "Class", aggregateNameRegex);
	mixin visitNode!(AST.StructDeclaration, "Struct", aggregateNameRegex);
	mixin visitNode!(AST.InterfaceDeclaration, "Interface", aggregateNameRegex);
	mixin visitNode!(AST.UnionDeclaration, "Union", aggregateNameRegex);
	mixin visitNode!(AST.EnumDeclaration, "Enum", aggregateNameRegex);
	mixin visitNode!(AST.FuncDeclaration, "Function", varFunNameRegex);

	/// A templated aggregate follows its aggregate's rule; mixin templates and type aliases may be named like types
	override void visit(AST.TemplateDeclaration templateDeclaration)
	{

		super.visit(templateDeclaration);

		if (templateDeclaration.ident is null)
		{
			return;
		}

		auto eponymous = DeclarationName.eponymousMembers(templateDeclaration.members, templateDeclaration.ident);
		AST.Dsymbol aggregate;
		bool hasAlias;

		foreach (member; eponymous)
		{
			hasAlias |= member.isAliasDeclaration() !is null;

			if (member.isAggregateDeclaration() !is null)
			{
				aggregate = member;
				break;
			}
		}

		auto templateName = cast(string) templateDeclaration.ident.toString();

		if (aggregate !is null && templateName.matchFirst(aggregateNameRegex).length == 0)
		{
			DeclarationName(this).addError(templateDeclaration.loc,
				DeclarationName.aggregateKind(aggregate), templateName);
		}

		if (aggregate !is null)
		{
			return;
		}

		const mayBeTypeNamed = templateDeclaration.ismixin || hasAlias;
		const matchesVariable = templateName.matchFirst(varFunNameRegex).length > 0;
		const matchesType = mayBeTypeNamed && templateName.matchFirst(aggregateNameRegex).length > 0;

		if (!matchesVariable && !matchesType)
		{
			DeclarationName(this).addError(templateDeclaration.loc, "Template", templateName);
		}
	}

	private template visitNode(NodeType, string nodeName, string regex)
	{
		override void visit(NodeType node)
		{
			super.visit(node);

			if (node.ident is null)
			{
				return;
			}

			auto nodeSymbolName = cast(string) node.ident.toString();

			if (nodeSymbolName.matchFirst(regex).length == 0)
			{
				DeclarationName(this).addError(node.loc, nodeName, nodeSymbolName);
			}
		}
	}


	private extern (D) static struct DeclarationName
	{
		StyleChecker analyzer;

		bool isWindowsFunctionWithNoBody(AST.Dsymbol symbol, LINK linkage)
		{
			auto fd = symbol.isFuncDeclaration();
			return linkage == LINK.windows && fd && !fd.fbody;
		}

		static string aggregateKind(AST.Dsymbol aggregate)
		{
			if (aggregate.isInterfaceDeclaration())
			{
				return "Interface";
			}

			if (aggregate.isClassDeclaration())
			{
				return "Class";
			}

			return aggregate.isUnionDeclaration() ? "Union" : "Struct";
		}

		static AST.Dsymbol[] eponymousMembers(AST.Dsymbols* members, Identifier name)
		{
			AST.Dsymbol[] found;

			found.reserve(members ? members.length : 0);

			foreach (member; members ? (*members)[] : null)
			{
				if (member.ident == name)
				{
					found ~= member;
				}

				auto attribute = member.isAttribDeclaration();

				if (attribute is null)
				{
					continue;
				}

				found ~= eponymousMembers(attribute.decl, name);
				const isConditional = member.dsym == DSYM.conditionalDeclaration
					|| member.isStaticIfDeclaration() !is null;

				if (isConditional)
				{
					found ~= eponymousMembers((cast(AST.ConditionalDeclaration) cast(void*) member).elsedecl, name);
				}
			}

			return found;
		}

		void addError(Loc loc, string nodeType, string nodeName)
		{
			import dscanner.analysis.source_range : findIdentifier;

			const name = findIdentifier(analyzer.source, loc.fileOffset, nodeName);
			analyzer.addErrorMessage([name.start, name.end], KEY, MSG.format(nodeType, nodeName));
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.style_check = Check.enabled;

	assertAnalyzerWarningsDMD(q{
		module getItem; /+
		       ^^^^^^^ [warn]: Module/package name 'getItem' does not match style guidelines. +/
	}c, sac);

	StaticAnalysisConfig camelCase = sac;
	camelCase.module_name_regex = `^[\p{Ll}_][\w\d]*$`;

	assertAnalyzerWarningsDMD(q{
		module crate.getItem;
	}c, camelCase);

	assertAnalyzerWarningsDMD(q{
		module crate.TimedCache; /+
		             ^^^^^^^^^^ [warn]: Module/package name 'TimedCache' does not match style guidelines. +/
	}c, camelCase);

	assertAnalyzerWarningsDMD(q{
		module AMODULE; /+
		       ^^^^^^^ [warn]: Module/package name 'AMODULE' does not match style guidelines. +/

		bool A_VARIABLE; // FIXME:
		bool a_variable; // ok
		bool aVariable; // ok

		void A_FUNCTION() {} // FIXME:
		class cat {} /+
		      ^^^ [warn]: Class name 'cat' does not match style guidelines. +/
		interface puma {} /+
		          ^^^^ [warn]: Interface name 'puma' does not match style guidelines. +/
		struct dog {} /+
		       ^^^ [warn]: Struct name 'dog' does not match style guidelines. +/
		enum racoon { a } /+
		     ^^^^^^ [warn]: Enum name 'racoon' does not match style guidelines. +/
		enum bool something = false;
		enum bool someThing = false;
		enum Cat { fritz, }
		enum Cat = Cat.fritz;
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		extern(Windows)
		{
			bool Fun0();
			extern(Windows) bool Fun1();
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		extern(Windows)
		{
			extern(D) bool Fun2(); /+
			               ^^^^ [warn]: Function name 'Fun2' does not match style guidelines. +/
			bool Fun3();
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		extern(Windows)
		{
			extern(C):
				extern(D) bool Fun4(); /+
				               ^^^^ [warn]: Function name 'Fun4' does not match style guidelines. +/
				bool Fun5(); /+
				     ^^^^ [warn]: Function name 'Fun5' does not match style guidelines. +/
		}
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		extern(Windows):
			bool Fun6();
			bool Fun7();
		extern(D):
			void okOkay();
			void NotReallyOkay(); /+
			     ^^^^^^^^^^^^^ [warn]: Function name 'NotReallyOkay' does not match style guidelines. +/
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		extern(Windows):
			bool WinButWithBody(){} /+
			     ^^^^^^^^^^^^^^ [warn]: Function name 'WinButWithBody' does not match style guidelines. +/
	}c, sac);

	assertAnalyzerWarningsDMD(q{
		class MemoryCrate(T) {}
		struct CacheEntry(T) {}
		interface Source(T) {}
		mixin template Proxy(T) {}
		template Unqual(T)
		{
			static if (is(T U == const U))
				alias Unqual = U;
			else
				alias Unqual = T;
		}
		template isNumber(T)
		{
			enum isNumber = true;
		}
		template IsEnumType(T) /+
		         ^^^^^^^^^^ [warn]: Template name 'IsEnumType' does not match style guidelines. +/
		{
			enum IsEnumType = is(T == enum);
		}
		class bad_cache(T) {} /+
		      ^^^^^^^^^ [warn]: Class name 'bad_cache' does not match style guidelines. +/
	}c, sac);

	stderr.writeln("Unittest for StyleChecker passed.");
}
