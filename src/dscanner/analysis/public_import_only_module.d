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
extern (C++) class PublicImportOnlyModuleCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"public_import_only_module_check";

	enum string KEY = "dscanner.style.public_import_only_module";
	enum string MESSAGE = "%s only re-exports other modules; rename it to package.d or add declarations.";

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.Module module_)
	{
		import std.format : format;

		if (isPackageFile(fileName))
		{
			return;
		}

		hasOtherDeclaration = false;
		firstPublicImport = null;
		collect(module_.members, false);

		if (hasOtherDeclaration || firstPublicImport is null)
		{
			return;
		}

		if (module_.md is null)
		{
			return addErrorMessage(qualifiedNameRange(firstPublicImport.loc.fileOffset), KEY, MESSAGE.format("This module"));
		}

		const nameRange = qualifiedNameRange(identifierRange(module_.md.loc.fileOffset, firstNameIdentifier(module_.md))[0]);
		addErrorMessage(nameRange, KEY, MESSAGE.format("Module `" ~ source[nameRange[0] .. nameRange[1]] ~ "`"));
	}

	extern (D) private size_t[2] qualifiedNameRange(size_t start)
	{
		import dscanner.analysis.source_range : qualifiedNameEnd;

		return [start, qualifiedNameEnd(source, start)];
	}

	extern (D) private static string firstNameIdentifier(const AST.ModuleDeclaration* declaration)
	{
		const firstPart = declaration.packages.length ? declaration.packages[0] : declaration.id;
		return firstPart.toString().idup;
	}

	extern (D) private void collect(AST.Dsymbols* members, bool isPublic)
	{
		if (members is null)
		{
			return;
		}

		foreach (member; *members)
		{
			collectMember(member, isPublic);
		}
	}

	extern (D) private void collectMember(AST.Dsymbol member, bool isPublic)
	{
		if (auto imported = member.isImport())
		{
			if (isPublic && firstPublicImport is null)
			{
				firstPublicImport = imported;
			}

			return;
		}

		if (auto visibilityDeclaration = member.isVisibilityDeclaration())
		{
			return collect(visibilityDeclaration.decl, visibilityDeclaration.visibility.kind == AST.Visibility.Kind.public_);
		}

		if (isTransparentAttribute(member))
		{
			return collect((cast(AST.AttribDeclaration) cast(void*) member).decl, isPublic);
		}

		if (isConditional(member))
		{
			auto conditionalDeclaration = cast(AST.ConditionalDeclaration) cast(void*) member;
			collect(conditionalDeclaration.decl, isPublic);
			return collect(conditionalDeclaration.elsedecl, isPublic);
		}

		hasOtherDeclaration = true;
	}

	extern (D) private static bool isTransparentAttribute(AST.Dsymbol member)
	{
		return member.dsym == AST.DSYM.storageClassDeclaration || member.dsym == AST.DSYM.userAttributeDeclaration
			|| member.dsym == AST.DSYM.linkDeclaration;
	}

	extern (D) private static bool isConditional(AST.Dsymbol member)
	{
		return member.dsym == AST.DSYM.conditionalDeclaration || member.dsym == AST.DSYM.staticIfDeclaration;
	}

	private bool hasOtherDeclaration;
	private AST.Import firstPublicImport;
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

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: Module `foo.all` only re-exports other modules; rename it to package.d or add declarations. +/
		public import std.stdio;
		public import std.file;
	}c, publicImportOnlyConfig());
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

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: Module `foo.all` only re-exports other modules; rename it to package.d or add declarations. +/
		import std.stdio;
		public import std.file;
		private import std.path;
	}c, publicImportOnlyConfig());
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

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: Module `foo.all` only re-exports other modules; rename it to package.d or add declarations. +/
		public:
		import std.stdio;
		import std.file;
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: Module `foo.all` only re-exports other modules; rename it to package.d or add declarations. +/
		public
		{
			import std.stdio;
		}
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: Module `foo.all` only re-exports other modules; rename it to package.d or add declarations. +/
		version (Windows)
		{
			public import std.stdio;
		}
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: Module `foo.all` only re-exports other modules; rename it to package.d or add declarations. +/
		static if (is(int))
		{
			public import std.stdio;
		}
		else
		{
			import std.file;
		}
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.all; /+
		       ^^^^^^^ [warn]: Module `foo.all` only re-exports other modules; rename it to package.d or add declarations. +/
		public import std.stdio, std.file;
	}c, publicImportOnlyConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.file;
		public import std.stdio; /+
		              ^^^^^^^^^ [warn]: This module only re-exports other modules; rename it to package.d or add declarations. +/
		public import std.path;
	}c, publicImportOnlyConfig());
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
