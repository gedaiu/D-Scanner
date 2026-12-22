module dscanner.analysis.module_name_matches_file;

import dscanner.analysis.base;

/// Checks that the module declaration agrees with the path of the analysed file
extern (C++) class ModuleNameMatchesFileCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"module_name_matches_file_check";

	enum string KEY = "dscanner.style.module_name_matches_file";
	enum string MESSAGE = "Module `%s` does not match the file path `%s`.";

	extern (D) this(string fileName)
	{
		super(fileName);
	}

	private const(char)[] moduleText;

	// the analysed path may be virtual (tests, stdin), so positions come from the parsed text
	override extern (D) const(char)[] source()
	{
		return moduleText;
	}

	override void visit(AST.Module mod)
	{
		import dmd.tokens : TOK;
		import dscanner.analysis.source_range : findToken, qualifiedNameEnd;
		import dscanner.utils : getModuleName;
		import std.algorithm.comparison : among;
		import std.format : format;

		if (mod.md is null)
		{
			return;
		}

		const moduleName = getModuleName(mod.md);

		if (fileName.among("", "stdin", "stdin.d") || modulePathMatches(moduleName, fileName))
		{
			return;
		}

		moduleText = cast(const(char)[]) mod.src[0 .. $ - 1];
		const moduleKeyword = findToken(moduleText, mod.md.loc.fileOffset, TOK.module_);
		const nameStart = findToken(moduleText, moduleKeyword.end, TOK.identifier).start;
		addErrorMessage([nameStart, qualifiedNameEnd(moduleText, nameStart)], KEY,
			format!MESSAGE(moduleName, fileName));
	}
}

bool modulePathMatches(const(char)[] moduleName, string path)
{
	import std.algorithm.searching : any, endsWith;
	import std.array : replace;
	import std.path : absolutePath, buildNormalizedPath, stripExtension;

	enum packageSuffix = "/package";
	const expectedPath = moduleName.replace(".", "/");
	const modulePath = path.replace("\\", "/").absolutePath.buildNormalizedPath.replace("\\", "/").stripExtension;
	const packagePath = modulePath.endsWith(packageSuffix) ? modulePath[0 .. $ - packageSuffix.length] : modulePath;
	return [modulePath, packagePath].any!(candidate => candidate == expectedPath
		|| candidate.endsWith("/" ~ expectedPath));
}

version (unittest)
{
	private void assertModuleWarnings(string path, string code)
	{
		import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
		import dscanner.analysis.helpers : assertAnalyzerWarningsDMDAt;

		StaticAnalysisConfig sac = disabledConfig();
		sac.module_name_matches_file_check = Check.enabled;
		assertAnalyzerWarningsDMDAt(path, code, sac);
	}
}

unittest
{
	assertModuleWarnings("src/foo/baz.d", q{
		module foo.bar; /+
		       ^^^^^^^ [warn]: Module `foo.bar` does not match the file path `src/foo/baz.d`. +/
	}c);
}

unittest
{
	assertModuleWarnings("src/foo/bar.d", q{
		module foo.bar;
	}c);
}

unittest
{
	assertModuleWarnings(`src\foo\bar.d`, q{
		module foo.bar;
	}c);
}

unittest
{
	assertModuleWarnings("src/foo/package.d", q{
		module foo;
	}c);
}

unittest
{
	assertModuleWarnings("stdin", q{
		module foo.bar;
	}c);
}

unittest
{
	assertModuleWarnings("stdin.d", q{
		module foo.bar;
	}c);
}

unittest
{
	assertModuleWarnings("", q{
		module foo.bar;
	}c);
}

unittest
{
	assertModuleWarnings("src/foo/baz.d", q{
		void main() {}
	}c);
}

unittest
{
	assertModuleWarnings("foo/bar.d", q{
		module foo.bar;
	}c);
}

unittest
{
	assertModuleWarnings("/abs/path/source/foo/bar.d", q{
		module foo.bar;
	}c);
}

unittest
{
	assertModuleWarnings("src/foo/bar.di", q{
		module foo.bar;
	}c);
}

unittest
{
	assertModuleWarnings("source/app.d", q{
		module app;
	}c);
}

unittest
{
	assertModuleWarnings("src/xfoo/bar.d", q{
		module foo.bar; /+
		       ^^^^^^^ [warn]: Module `foo.bar` does not match the file path `src/xfoo/bar.d`. +/
	}c);
}

unittest
{
	assertModuleWarnings("src/foo/xbar.d", q{
		module foo.bar; /+
		       ^^^^^^^ [warn]: Module `foo.bar` does not match the file path `src/foo/xbar.d`. +/
	}c);
}

unittest
{
	assertModuleWarnings("src/Foo/bar.d", q{
		module foo.bar; /+
		       ^^^^^^^ [warn]: Module `foo.bar` does not match the file path `src/Foo/bar.d`. +/
	}c);
}

unittest
{
	assertModuleWarnings("src/baz/package.d", q{
		module foo; /+
		       ^^^ [warn]: Module `foo` does not match the file path `src/baz/package.d`. +/
	}c);
}

unittest
{
	assertModuleWarnings("src/foo/package.di", q{
		module foo;
	}c);
}

unittest
{
	assertModuleWarnings("foo/package.d", q{
		module foo;
	}c);
}

unittest
{
	import std.file : chdir, getcwd, mkdir, mkdirRecurse, rmdirRecurse, tempDir;
	import std.path : buildPath;
	import std.conv : to;
	import std.process : thisProcessID;

	const previousDir = getcwd();
	const root = buildPath(tempDir, "dscanner-module-name-test-" ~ thisProcessID.to!string);
	const nestedDir = buildPath(root, "src", "dscanner", "analysis");
	mkdir(root);
	scope (exit)
	{
		chdir(previousDir);
		rmdirRecurse(root);
	}

	mkdirRecurse(nestedDir);
	chdir(nestedDir);

	assert(modulePathMatches("dscanner.analysis.nested_if", "nested_if.d"));
	assert(modulePathMatches("dscanner.analysis.nested_if", "./nested_if.d"));
	assert(!modulePathMatches("dscanner.other.nested_if", "nested_if.d"));
}
