module dscanner.analysis.test_imports_subject;

import dscanner.analysis.base;
import dscanner.analysis.source_range : qualifiedNameEnd, tokensFrom;
import std.algorithm.searching : endsWith, startsWith;
import std.array : join;
import std.range : drop;
import std.format : format;

/// Checks that a test module imports the module it is named after
extern (C++) final class TestImportsSubjectCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"test_imports_subject_check";

	enum string KEY = "dscanner.style.test_imports_subject";
	enum string MESSAGE = "Test module `%s` never imports `%s`.";

	extern (D) this(string fileName)
	{
		super(fileName);
	}

	override void visit(AST.Module mod)
	{
		if (mod.md is null)
		{
			return;
		}

		string[] moduleName;

		moduleName.reserve(mod.md.packages.length + 1);

		foreach (package_; mod.md.packages)
		{
			moduleName ~= package_.toString().idup;
		}

		moduleName ~= mod.md.id.toString().idup;

		const subject = TestModulePath.subjectOf(moduleName);

		if (subject.length == 0 || !TestModulePath.subjectExists(fileName, moduleName, subject))
		{
			return;
		}

		auto collector = new ImportedModuleCollector!AST;
		mod.accept(collector);

		foreach (imported; collector.modules)
		{
			if (subject.startsWith(imported))
			{
				return;
			}
		}

		auto declaration = mod.md;
		const nameToken = tokensFrom(source, declaration.loc.fileOffset).drop(1).front;
		addErrorMessage([nameToken.start, qualifiedNameEnd(source, nameToken.start)], KEY,
			format!MESSAGE(moduleName.join("."), subject.join(".")));
	}
}

private static immutable testSuffixes = ["_test", "_tests", "_spec", "Test", "Tests"];
private static immutable testPackages = ["test", "tests"];

private struct TestModulePath
{
	/// Removes a leading test package and a trailing test suffix, returning null if neither matched.
	static const(string)[] subjectOf(const string[] moduleName)
	{
		import std.algorithm.searching : canFind;

		const isInTestPackage = moduleName.length >= 2 && testPackages.canFind(moduleName[0]);
		const remainder = isInTestPackage ? moduleName[1 .. $] : moduleName;
		const lastSegment = remainder[$ - 1];
		const suffixLength = testSuffixLength(lastSegment);

		if (!isInTestPackage && suffixLength == 0)
		{
			return null;
		}

		return remainder[0 .. $ - 1] ~ lastSegment[0 .. $ - suffixLength];
	}

	/// Looks for the subject module at the project root or in its `source` and `src` directories.
	static bool subjectExists(string fileName, const string[] moduleName, const(string)[] subject)
	{
		import std.algorithm.searching : canFind;
		import std.file : exists, getcwd;
		import std.path : absolutePath, buildPath, dirName;

		auto testDirectory = fileName.absolutePath.dirName;
		auto roots = [testDirectory, getcwd()];
		const packagePath = buildPath(moduleName[0 .. $ - 1]);

		if (packagePath.length == 0 || testDirectory.endsWith(packagePath))
		{
			roots ~= moduleRoot(testDirectory, cast(ptrdiff_t) moduleName.length - 1);
		}

		const subjectPath = buildPath(subject);
		const testFile = fileName.absolutePath;
		// a top level `tests/auth.d` names `auth`, which resolves back to the test file itself
		const isSubjectFile = (string path) => path != testFile && path.exists;
		bool containsSubject(string root)
		{
			foreach (layout; ["", "source", "src"])
			{
				if (isSubjectFile(buildPath(root, layout, subjectPath ~ ".d"))
					|| isSubjectFile(buildPath(root, layout, subjectPath, "package.d")))
				{
					return true;
				}
			}

			return false;
		}

		foreach (root; roots)
		{
			if (containsSubject(root))
			{
				return true;
			}
		}

		return false;
	}

	static string moduleRoot(string moduleDirectory, size_t packageDepth)
	{
		import std.path : dirName;

		auto directory = moduleDirectory;

		foreach (_; 0 .. packageDepth)
		{
			directory = directory.dirName;
		}

		return directory;
	}

	static size_t testSuffixLength(string segment)
	{
		import std.algorithm.searching : endsWith;

		foreach (suffix; testSuffixes)
		{
			if (segment.length > suffix.length && segment.endsWith(suffix))
			{
				return suffix.length;
			}
		}

		return 0;
	}
}

version (unittest)
{
	private auto enabledConfig()
	{
		import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;

		StaticAnalysisConfig config = disabledConfig();
		config.test_imports_subject_check = Check.enabled;
		return config;
	}

	/// The subjects the tests name exist beside the analysed file, as they would in a real project
	private void assertWithSubjects(string code, string file = __FILE__, size_t line = __LINE__)
	{
		import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, TestLocation, TestProject;

		assertAnalyzerWarningsDMD(code, enabledConfig(), AnalysisPhase.syntax, TestProject("test.d",
			["foo/bar.d": "module foo.bar;", "bar.d": "module bar;", "demo.d": "module demo;"]),
				TestLocation(file, line));
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, TestProject;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarningsDMD(q{
		module tests.crate.http.get;
	}c, enabledConfig(), AnalysisPhase.syntax,
		TestProject("tests/crate/http/get.d"));

	assertAnalyzerWarningsDMD(q{
		module foo.bar_test;
		import std.stdio;
	}c, enabledConfig(), AnalysisPhase.syntax, TestProject("test.d"));

	assertAnalyzerWarningsDMD(q{
		module tests.crate.http.router; /+
		       ^^^^^^^^^^^^^^^^^^^^^^^ [warn]: %s +/
	}c.format(
		TestImportsSubjectCheck!ASTCodegen.MESSAGE.format("tests.crate.http.router", "crate.http.router"),
	), enabledConfig(), AnalysisPhase.syntax,
		TestProject("tests/crate/http/router.d", ["source/crate/http/router.d": "module crate.http.router;"]));

	assertAnalyzerWarningsDMD(q{
		module tests.crate.http.package_;
	}c, enabledConfig(), AnalysisPhase.syntax,
		TestProject("tests/crate/http/package_.d", ["src/crate/http/other.d": "module crate.http.other;"]));

	assertAnalyzerWarningsDMD(q{
		module tests.auth;
		import app.auth;
	}c, enabledConfig(), AnalysisPhase.syntax, TestProject("tests/auth.d", ["source/app/auth.d": "module app.auth;"]));

	assertAnalyzerWarningsDMD(q{
		module tests.crate.http; /+
		       ^^^^^^^^^^^^^^^^ [warn]: Test module `tests.crate.http` never imports `crate.http`. +/
	}c, enabledConfig(), AnalysisPhase.syntax,
		TestProject("tests/crate/http.d", ["src/crate/http/package.d": "module crate.http;"]));
}

unittest
{
	assertWithSubjects(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
	}c);

	assertWithSubjects(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
		import std.stdio;
		import foo.baz;
	}c);

	assertWithSubjects(q{
		module bar_test; /+
		       ^^^^^^^^ [warn]: Test module `bar_test` never imports `bar`. +/
	}c);
}

unittest
{
	assertWithSubjects(q{
		module foo.barTest; /+
		       ^^^^^^^^^^^ [warn]: Test module `foo.barTest` never imports `foo.bar`. +/
	}c);

	assertWithSubjects(q{
		module foo.bar_spec; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_spec` never imports `foo.bar`. +/
	}c);

	assertWithSubjects(q{
		module foo.bar_tests; /+
		       ^^^^^^^^^^^^^ [warn]: Test module `foo.bar_tests` never imports `foo.bar`. +/
	}c);

	assertWithSubjects(q{
		module foo.barTests; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.barTests` never imports `foo.bar`. +/
	}c);
}

unittest
{
	assertWithSubjects(q{
		module tests.foo.bar; /+
		       ^^^^^^^^^^^^^ [warn]: Test module `tests.foo.bar` never imports `foo.bar`. +/
	}c);

	assertWithSubjects(q{
		module test.foo.bar; /+
		       ^^^^^^^^^^^^ [warn]: Test module `test.foo.bar` never imports `foo.bar`. +/
	}c);

	assertWithSubjects(q{
		module tests.foo.bar_test; /+
		       ^^^^^^^^^^^^^^^^^^ [warn]: Test module `tests.foo.bar_test` never imports `foo.bar`. +/
	}c);
}

unittest
{
	assertWithSubjects(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
		import foo.ba;
	}c);

	assertWithSubjects(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
		import foobar;
		import foo.bar_test_helpers;
	}c);

	assertWithSubjects(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
		import foo.bar.internal;
	}c);

	assertWithSubjects(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
		import foo.baz;
	}c);
}

unittest
{
	assertWithSubjects(q{
		module foo.bar;
	}c);

	assertWithSubjects(q{
		module foo.contest;
	}c);

	assertWithSubjects(q{
		module foo.latest;
	}c);

	assertWithSubjects(q{
		module foo.attestation;
	}c);

	assertWithSubjects(q{
		module foo.testing;
	}c);

	assertWithSubjects(q{
		module foo.Testable;
	}c);

	assertWithSubjects(q{
		module tests;
	}c);

	assertWithSubjects(q{
		module testing.foo;
	}c);

	assertWithSubjects(q{
		module _test;
	}c);

	assertWithSubjects(q{
		module Test;
	}c);

	assertWithSubjects(q{
		import std.stdio;
	}c);
}

unittest
{
	assertWithSubjects(q{
		module foo.bar_test;
		import foo.bar;
	}c);

	assertWithSubjects(q{
		module foo.bar_test;
		import foo.bar : baz;
	}c);

	assertWithSubjects(q{
		module foo.bar_test;
		import bar = foo.bar;
	}c);

	assertWithSubjects(q{
		module foo.bar_test;
		static import foo.bar;
	}c);

	assertWithSubjects(q{
		module foo.bar_test;
		public import foo.bar;
	}c);

	assertWithSubjects(q{
		module foo.bar_test;
		import std.stdio, foo.bar, std.file;
	}c);

	assertWithSubjects(q{
		module foo.bar_test;
		import std.stdio;
		import std.file;
		import foo.bar;
	}c);
}

unittest
{
	assertWithSubjects(q{
		module foo.bar_test;
		unittest
		{
			import foo.bar;
		}
	}c);

	assertWithSubjects(q{
		module foo.bar_test;
		void helper()
		{
			import foo.bar;
		}
	}c);

	assertWithSubjects(q{
		module foo.bar_test;
		version (linux)
		{
			import foo.bar;
		}
	}c);

	assertWithSubjects(q{
		module foo.bar_test;
		static if (is(int))
		{
			import foo.bar;
		}
	}c);
}

unittest
{
	assertWithSubjects(q{
		module foo.bar_test;
		import foo;
	}c);

	assertWithSubjects(q{
		module foo.bar.baz_test;
		import foo.bar;
	}c);

	assertWithSubjects(q{
		module tests.foo.bar;
		import foo.bar;
	}c);

	assertWithSubjects(q{
		module tests.foo.bar_test;
		import foo.bar;
	}c);

	assertWithSubjects(q{
		module bar_test;
		import bar;
	}c);

	assertWithSubjects(q{
		module foo.bar_spec;
		import foo.bar;
	}c);

	assertWithSubjects(q{
		module foo.barTest;
		import foo.bar;
	}c);
}

unittest
{
	assertWithSubjects(q{
		module demo_test;
		static foreach (i; 0 .. (() { import demo; return 1; })()) {}
	}c);

	assertWithSubjects(q{
		module demo_test; /+
		       ^^^^^^^^^ [warn]: Test module `demo_test` never imports `demo`. +/
		static foreach (i; 0 .. (() { import other; return 1; })()) {}
	}c);
}
