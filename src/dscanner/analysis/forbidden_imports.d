module dscanner.analysis.forbidden_imports;

import dscanner.analysis.base;

/// Checks for imports of modules or packages listed in a configurable list
extern (C++) final class ForbiddenImportsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"forbidden_imports_check";

	enum string KEY = "dscanner.style.forbidden_imports";
	enum string MESSAGE = "Import of `%s` is forbidden.";

	string[][] forbiddenImports;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, string forbiddenImports = "")
	{
		import std.array : split;

		super(fileName, testCode);
		const paths = configuredNames(forbiddenImports);
		this.forbiddenImports.length = paths.length;

		foreach (index, path; paths)
		{
			this.forbiddenImports[index] = path.split('.');
		}
	}

	override void visit(AST.StaticForeachDeclaration declaration)
	{
		super.visit(declaration);
		acceptStaticForeachOperands(declaration.sfe, this);
	}

	override void visit(AST.Import imported)
	{
		import std.algorithm.searching : startsWith;
		import std.array : join;
		import std.format : format;
		import dscanner.analysis.source_range : qualifiedNameEnd;

		string[] path;

		path.reserve(imported.packages.length + 1);

		foreach (package_; imported.packages)
		{
			path ~= package_.toString().idup;
		}

		path ~= imported.id.toString().idup;
		const modulePath = path.join(".");

		foreach (forbidden; forbiddenImports)
		{
			if (!path.startsWith(forbidden))
			{
				continue;
			}

			const start = imported.loc.fileOffset;
			addErrorMessage([start, qualifiedNameEnd(source, start)], KEY, MESSAGE.format(modulePath));
			break;
		}
	}
}

version (unittest)
{
	private auto forbiddingConfig(string forbiddenImports)
	{
		import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;

		StaticAnalysisConfig config = disabledConfig();
		config.forbidden_imports_check = Check.enabled;
		config.forbidden_imports = forbiddenImports;
		return config;
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		import std.stdio; /+
		       ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("core.stdc");

	assertAnalyzerWarnings(q{
		import core.stdc.stdio; /+
		       ^^^^^^^^^^^^^^^ [warn]: Import of `core.stdc.stdio` is forbidden. +/
		import core.stdc.string; /+
		       ^^^^^^^^^^^^^^^^ [warn]: Import of `core.stdc.string` is forbidden. +/
		import core.stdc; /+
		       ^^^^^^^^^ [warn]: Import of `core.stdc` is forbidden. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		import io = std.stdio; /+
		            ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		import std.file, std.stdio, std.path; /+
		                 ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		import std.stdio : writeln; /+
		       ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		static import std.stdio; /+
		              ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
		public import std.stdio; /+
		              ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		void test()
		{
			import std.stdio; /+
			       ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
		}
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		version (Windows)
		{
			import std.stdio; /+
			       ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
		}
		static if (is(int))
		{
			import std.stdio; /+
			       ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
		}
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio, std.file");

	assertAnalyzerWarnings(q{
		import std.stdio; /+
		       ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
		import std.file; /+
		       ^^^^^^^^ [warn]: Import of `std.file` is forbidden. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("");

	assertAnalyzerWarnings(q{
		import std.stdio;
		import std.file;
		import core.stdc.stdio;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.path,std.conv");

	assertAnalyzerWarnings(q{
		import std.file;
		import std.stdio;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.std");

	assertAnalyzerWarnings(q{
		import std.stdio;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		import std;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		import std.string;
		import std.stdiox;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("core.stdc");

	assertAnalyzerWarnings(q{
		import core.stdcx;
		import core.stdcx.stdio;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		void test(int x)
		{
			std.stdio.writeln(x);
		}
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig(" , ,");

	assertAnalyzerWarnings(q{
		import std.stdio;
		import std.file;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig(" , std.stdio ,, ");

	assertAnalyzerWarnings(q{
		import std.file;
		import std.stdio; /+
		       ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		module std.stdio;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		static foreach (i; 0 .. (() { import std.stdio; return 1; })()) {} /+
		                                     ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = forbiddingConfig("std.stdio");

	assertAnalyzerWarnings(q{
		static foreach (i; 0 .. (() { import std.file; return 1; })()) {}
	}c, sac);
}
