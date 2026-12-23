module dscanner.analysis.public_import_only_module;

import dscanner.analysis.base;

/// Whether `fileName`, with `/` or `\` separators, names a package.d or package.di file
bool isPackageFile(string fileName)
{
	import std.string : lastIndexOfAny;

	const baseName = fileName[fileName.lastIndexOfAny("/\\") + 1 .. $];
	return baseName == "package.d" || baseName == "package.di";
}

/// Checks for modules that only re-export other modules, outside package.d
extern (C++) final class PublicImportOnlyModuleCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	private alias VisibilityKind = AST.Visibility.Kind;
	mixin AnalyzerInfo!"public_import_only_module_check";

	enum string KEY = "dscanner.style.public_import_only_module";
	enum string MESSAGE = "%s only re-exports other modules; rename it to package.d or add declarations.";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.Module module_)
	{
		import std.format : format;

		if (isPackageFile(fileName))
		{
			return;
		}

		declarations.hasOtherDeclaration = false;
		declarations.firstPublicImport = null;
		declarations.collect(module_.members, VisibilityKind.private_);

		if (declarations.hasOtherDeclaration || declarations.firstPublicImport is null)
		{
			return;
		}

		if (module_.md is null)
		{
			const firstImport = declarations.firstPublicImport;
			return addErrorMessage(ModuleName(this).qualifiedNameRange(firstImport.loc.fileOffset),
				KEY, MESSAGE.format("This module"));
		}

		auto declaration = module_.md;
		const nameRange = ModuleName(this).qualifiedNameRange(identifierRange(declaration.loc.fileOffset,
			ModuleName.firstNameIdentifier(declaration))[0]);
		addErrorMessage(nameRange, KEY, MESSAGE.format("Module `" ~ source[nameRange[0] .. nameRange[1]] ~ "`"));
	}

	private extern (D) static struct ModuleDeclarations
	{
		bool hasOtherDeclaration;
		AST.Import firstPublicImport;

		void collect(AST.Dsymbols* members, VisibilityKind visibility)
		{
			if (members is null)
			{
				return;
			}

			foreach (member; *members)
			{
				collectMember(member, visibility);
			}
		}

		void collectMember(AST.Dsymbol member, VisibilityKind visibility)
		{
			auto imported = member.isImport();

			if (imported && visibility == VisibilityKind.public_ && firstPublicImport is null)
			{
				firstPublicImport = imported;
			}

			if (imported)
			{
				return;
			}

			if (auto visibilityDeclaration = member.isVisibilityDeclaration())
			{
				return collect(visibilityDeclaration.decl, visibilityDeclaration.visibility.kind);
			}

			if (isTransparentAttribute(member))
			{
				return collect((cast(AST.AttribDeclaration) cast(void*) member).decl, visibility);
			}

			if (isConditional(member))
			{
				auto conditionalDeclaration = cast(AST.ConditionalDeclaration) cast(void*) member;
				collect(conditionalDeclaration.decl, visibility);
				return collect(conditionalDeclaration.elsedecl, visibility);
			}

			hasOtherDeclaration = true;
		}

		static bool isTransparentAttribute(AST.Dsymbol member)
		{
			return member.dsym == AST.DSYM.storageClassDeclaration || member.dsym == AST.DSYM.userAttributeDeclaration
				|| member.dsym == AST.DSYM.linkDeclaration;
		}

		static bool isConditional(AST.Dsymbol member)
		{
			return member.dsym == AST.DSYM.conditionalDeclaration || member.dsym == AST.DSYM.staticIfDeclaration;
		}
	}

	ModuleDeclarations declarations;

	private extern (D) static struct ModuleName
	{
		PublicImportOnlyModuleCheck analyzer;

		size_t[2] qualifiedNameRange(size_t start)
		{
			import dscanner.analysis.source_range : qualifiedNameEnd;

			return [start, qualifiedNameEnd(analyzer.source, start)];
		}

		static string firstNameIdentifier(const AST.ModuleDeclaration* declaration)
		{
			const firstPart = declaration.packages.length ? declaration.packages[0] : declaration.id;
			return firstPart.toString().idup;
		}
	}
}

version (unittest)
{
	private auto publicImportOnlyConfig()
	{
		import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;

		StaticAnalysisConfig config = disabledConfig();
		config.public_import_only_module_check = Check.enabled;
		return config;
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: %s +/
		public import std.stdio;
		public import std.file;
	}c.format(
		PublicImportOnlyModuleCheck!ASTCodegen.MESSAGE.format("Module `foo.all`"),
	), publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		void helper() {}
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		import std.stdio;
		private import std.file;
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: %s +/
		import std.stdio;
		public import std.file;
		private import std.path;
	}c.format(
		PublicImportOnlyModuleCheck!ASTCodegen.MESSAGE.format("Module `foo.all`"),
	), publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		alias Text = string;
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		unittest {}
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		enum Flag { yes }
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		mixin template Tmpl() {}
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		mixin("int x;");
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		struct Box {}
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		int counter;
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		shared static this() {}
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		version (Windows)
		{
			void helper() {}
		}
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		public import std.stdio;
		version (Windows)
		{
			import std.file;
		}
		else
		{
			void helper() {}
		}
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all;
		import std.stdio;
		static import std.file;
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: %s +/
		public:
		import std.stdio;
		import std.file;
	}c.format(
		PublicImportOnlyModuleCheck!ASTCodegen.MESSAGE.format("Module `foo.all`"),
	), publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: %s +/
		public
		{
			import std.stdio;
		}
	}c.format(
		PublicImportOnlyModuleCheck!ASTCodegen.MESSAGE.format("Module `foo.all`"),
	), publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: %s +/
		version (Windows)
		{
			public import std.stdio;
		}
	}c.format(
		PublicImportOnlyModuleCheck!ASTCodegen.MESSAGE.format("Module `foo.all`"),
	), publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: %s +/
		static if (is(int))
		{
			public import std.stdio;
		}
		else
		{
			import std.file;
		}
	}c.format(
		PublicImportOnlyModuleCheck!ASTCodegen.MESSAGE.format("Module `foo.all`"),
	), publicImportOnlyConfig());
}

unittest
{
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: %s +/
		public import std.stdio, std.file;
	}c.format(
		PublicImportOnlyModuleCheck!ASTCodegen.MESSAGE.format("Module `foo.all`"),
	), publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		import std.file;
		public import std.stdio; /+
		              ^^^^^^^^^ [warn]: %s +/
		public import std.path;
	}c.format(
		PublicImportOnlyModuleCheck!ASTCodegen.MESSAGE.format("This module"),
	), publicImportOnlyConfig());
}

unittest
{
	assert(isPackageFile("package.d"));
	assert(isPackageFile("package.di"));
	assert(isPackageFile("src/foo/package.d"));
	assert(isPackageFile("src\\foo\\package.di"));
	assert(isPackageFile("C:\\foo/bar\\package.d"));
}

unittest
{
	assert(!isPackageFile("test.d"));
	assert(!isPackageFile("mypackage.d"));
	assert(!isPackageFile("package.d.txt"));
	assert(!isPackageFile("foo/package.dx"));
	assert(!isPackageFile("package.d/other.d"));
	assert(!isPackageFile(""));
}

unittest
{
	import dmd.astcodegen : ASTCodegen;
	import dscanner.analysis.rundmd : parseDmdModule;

	const code = q{
		module foo;
		public import std.stdio;
		public import std.file;
	}c;
	auto check = new PublicImportOnlyModuleCheck!ASTCodegen("src/foo/package.d");
	parseDmdModule("src/foo/package.d", code).accept(check);

	assert(check.messages.length == 0);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module api;
		public { deprecated("use std.stdio") import std.stdio; void helper() {} }
	}c, publicImportOnlyConfig());

	assertAnalyzerWarnings(q{
		module api; /+
		       ^^^ [warn]: Module `api` only re-exports other modules; rename it to package.d or add declarations. +/
		public { deprecated("use std.stdio") import std.stdio; }
	}c, publicImportOnlyConfig());

	assertAnalyzerWarnings(q{
		module api; /+
		       ^^^ [warn]: Module `api` only re-exports other modules; rename it to package.d or add declarations. +/
		public { @("tag") import std.stdio; }
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module api; /+
		       ^^^ [warn]: Module `api` only re-exports other modules; rename it to package.d or add declarations. +/
		public { extern(D) { import std.stdio; } }
	}c, publicImportOnlyConfig());
}
