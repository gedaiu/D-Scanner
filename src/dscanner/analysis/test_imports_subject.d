module dscanner.analysis.test_imports_subject;

import dscanner.analysis.base;
import dscanner.analysis.source_range : qualifiedNameEnd, tokensFrom;
import std.algorithm.searching : any, startsWith;
import std.array : join;
import std.range : drop;
import std.format : format;

/// Checks that a test module imports the module it is named after
extern (C++) class TestImportsSubjectCheck(AST) : BaseAnalyzerDmd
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
			return;

		string[] moduleName;
		foreach (package_; mod.md.packages)
			moduleName ~= package_.toString().idup;
		moduleName ~= mod.md.id.toString().idup;

		const subject = subjectOf(moduleName);
		if (subject.length == 0)
			return;

		auto collector = new ImportedModuleCollector!AST;
		mod.accept(collector);
		if (collector.modules.any!(imported => subject.startsWith(imported)))
			return;

		const nameToken = tokensFrom(source, mod.md.loc.fileOffset).drop(1).front;
		addErrorMessage([nameToken.start, qualifiedNameEnd(source, nameToken.start)], KEY,
			format!MESSAGE(moduleName.join("."), subject.join(".")));
	}
}

private enum testSuffixes = ["_test", "_tests", "_spec", "Test", "Tests"];
private enum testPackages = ["test", "tests"];

/// The module a test module is named after, or null when `moduleName` is not a test module.
/// A leading `test` or `tests` package is dropped first, then a test suffix is removed from
/// the last segment; either one alone makes a test module.
private const(string)[] subjectOf(const string[] moduleName)
{
	import std.algorithm.searching : canFind;

	const isInTestPackage = moduleName.length >= 2 && testPackages.canFind(moduleName[0]);
	const remainder = isInTestPackage ? moduleName[1 .. $] : moduleName;
	const lastSegment = remainder[$ - 1];
	const suffixLength = testSuffixLength(lastSegment);
	if (!isInTestPackage && suffixLength == 0)
		return null;
	return remainder[0 .. $ - 1] ~ lastSegment[0 .. $ - suffixLength];
}

private size_t testSuffixLength(string segment)
{
	import std.algorithm.searching : endsWith, find;

	const suffixes = testSuffixes.find!(suffix => segment.length > suffix.length && segment.endsWith(suffix));
	return suffixes.length == 0 ? 0 : suffixes[0].length;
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
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
		import std.stdio;
		import foo.baz;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module bar_test; /+
		       ^^^^^^^^ [warn]: Test module `bar_test` never imports `bar`. +/
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.barTest; /+
		       ^^^^^^^^^^^ [warn]: Test module `foo.barTest` never imports `foo.bar`. +/
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_spec; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_spec` never imports `foo.bar`. +/
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_tests; /+
		       ^^^^^^^^^^^^^ [warn]: Test module `foo.bar_tests` never imports `foo.bar`. +/
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.barTests; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.barTests` never imports `foo.bar`. +/
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module tests.foo.bar; /+
		       ^^^^^^^^^^^^^ [warn]: Test module `tests.foo.bar` never imports `foo.bar`. +/
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module test.foo.bar; /+
		       ^^^^^^^^^^^^ [warn]: Test module `test.foo.bar` never imports `foo.bar`. +/
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module tests.foo.bar_test; /+
		       ^^^^^^^^^^^^^^^^^^ [warn]: Test module `tests.foo.bar_test` never imports `foo.bar`. +/
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
		import foo.ba;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
		import foobar;
		import foo.bar_test_helpers;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
		import foo.bar.internal;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test; /+
		       ^^^^^^^^^^^^ [warn]: Test module `foo.bar_test` never imports `foo.bar`. +/
		import foo.baz;
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.bar;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.contest;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.latest;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.attestation;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.testing;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.Testable;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module tests;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module testing.foo;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module _test;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module Test;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.stdio;
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		import foo.bar;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		import foo.bar : baz;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		import bar = foo.bar;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		static import foo.bar;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		public import foo.bar;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		import std.stdio, foo.bar, std.file;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		import std.stdio;
		import std.file;
		import foo.bar;
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		unittest
		{
			import foo.bar;
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		void helper()
		{
			import foo.bar;
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		version (linux)
		{
			import foo.bar;
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		static if (is(int))
		{
			import foo.bar;
		}
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module foo.bar_test;
		import foo;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar.baz_test;
		import foo.bar;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module tests.foo.bar;
		import foo.bar;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module tests.foo.bar_test;
		import foo.bar;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module bar_test;
		import bar;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.bar_spec;
		import foo.bar;
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module foo.barTest;
		import foo.bar;
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		module demo_test;
		static foreach (i; 0 .. (() { import demo; return 1; })()) {}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		module demo_test; /+
		       ^^^^^^^^^ [warn]: Test module `demo_test` never imports `demo`. +/
		static foreach (i; 0 .. (() { import other; return 1; })()) {}
	}c, enabledConfig());
}
