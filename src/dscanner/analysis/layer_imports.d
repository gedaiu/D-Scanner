module dscanner.analysis.layer_imports;

import dscanner.analysis.base;
import dmd.identifier : Identifier;

/// Checks for imports that point from a lower package layer to a higher one
extern (C++) class LayerImportsCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"layer_imports_check";

	enum string KEY = "dscanner.style.layer_imports";
	enum string MESSAGE = "Module `%s` in layer `%s` imports `%s` from the higher layer `%s`.";

	private string[] layerNames;
	private string[][] layers;
	private string[] currentModule;
	private size_t currentLayer = noLayer;

	extern (D) this(string fileName, bool skipTests = false, string importLayers = "")
	{
		import std.algorithm.iteration : filter, map, splitter;
		import std.array : array, split;
		import std.string : strip;

		super(fileName, skipTests);
		layerNames = importLayers
			.splitter(',')
			.map!strip
			.filter!"a.length"
			.array;
		layers = layerNames.map!(entry => entry.split('.')).array;
	}

	override void visit(AST.Module mod)
	{
		if (mod.md is null)
			return;

		currentModule = modulePath(mod.md.packages, mod.md.id);
		currentLayer = layerOf(layers, currentModule);
		super.visit(mod);
	}

	override void visit(AST.StaticForeachDeclaration declaration)
	{
		super.visit(declaration);
		acceptStaticForeachOperands(declaration.sfe, this);
	}

	override void visit(AST.Import imported)
	{
		import std.array : join;
		import std.format : format;
		import dscanner.analysis.source_range : qualifiedNameEnd;

		const path = modulePath(imported.packages, imported.id);
		const importedLayer = layerOf(layers, path);
		if (currentLayer == noLayer || importedLayer >= currentLayer)
			return;

		const start = imported.loc.fileOffset;
		addErrorMessage([start, qualifiedNameEnd(source, start)], KEY,
			MESSAGE.format(currentModule.join("."), layerNames[currentLayer], path.join("."), layerNames[importedLayer]));
	}

	extern (D) private static string[] modulePath(Identifier[] packages, Identifier id)
	{
		string[] path;
		foreach (package_; packages)
			path ~= package_.toString().idup;
		path ~= id.toString().idup;
		return path;
	}
}

private enum size_t noLayer = size_t.max;

private size_t layerOf(const string[][] layers, const string[] path)
{
	import std.algorithm.searching : startsWith;

	size_t bestLayer = noLayer;
	size_t bestLength;
	foreach (index, layer; layers)
	{
		if (!path.startsWith(layer) || layer.length <= bestLength)
			continue;
		bestLayer = index;
		bestLength = layer.length;
	}
	return bestLayer;
}

version (unittest)
{
	private auto layeringConfig(string importLayers)
	{
		import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;

		StaticAnalysisConfig config = disabledConfig();
		config.layer_imports_check = Check.enabled;
		config.import_layers = importLayers;
		return config;
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module domain.user;
		import app.main; /+
		       ^^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.main` from the higher layer `app`. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("");

	assertAnalyzerWarnings(q{
		module domain.user;
		import app.main;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module tools.build;
		import app.main;
		import domain.user;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain,infra");

	assertAnalyzerWarnings(q{
		module app.main;
		import domain.user;
		import infra.db;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module domain.user;
		import domain.order;
		import domain;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module domain.user;
		import std.stdio;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		import app.main;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module domainx.user;
		import app.main;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module domain.user;
		import appx.main;
		import application;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain,app.ui");

	assertAnalyzerWarnings(q{
		module domain.user;
		import app.ui.widget;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig(" , app ,, domain , ");

	assertAnalyzerWarnings(q{
		module domain.user;
		import domain.order;
		import app.main; /+
		       ^^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.main` from the higher layer `app`. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain,infra");

	assertAnalyzerWarnings(q{
		module domain.user;
		import app.main; /+
		       ^^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.main` from the higher layer `app`. +/
		import infra.db;
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain,infra");

	assertAnalyzerWarnings(q{
		module infra.db.pool;
		import app.ui.window; /+
		       ^^^^^^^^^^^^^ [warn]: Module `infra.db.pool` in layer `infra` imports `app.ui.window` from the higher layer `app`. +/
		import domain.user; /+
		       ^^^^^^^^^^^ [warn]: Module `infra.db.pool` in layer `infra` imports `domain.user` from the higher layer `domain`. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module domain.user;
		import ui = app.main; /+
		            ^^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.main` from the higher layer `app`. +/
		import app.render : draw; /+
		       ^^^^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.render` from the higher layer `app`. +/
		static import app.config; /+
		              ^^^^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.config` from the higher layer `app`. +/
		public import app.api; /+
		              ^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.api` from the higher layer `app`. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module domain.user;
		import
			app.main, /+
			^^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.main` from the higher layer `app`. +/
			domain.order,
			std.stdio,
			app.config; /+
			^^^^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.config` from the higher layer `app`. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module domain.user;

		void test()
		{
			import app.main; /+
			       ^^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.main` from the higher layer `app`. +/
		}

		version (Windows)
		{
			import app.win; /+
			       ^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.win` from the higher layer `app`. +/
		}
		static if (is(int))
		{
			import app.meta; /+
			       ^^^^^^^^ [warn]: Module `domain.user` in layer `domain` imports `app.meta` from the higher layer `app`. +/
		}
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain,app.ui");

	assertAnalyzerWarnings(q{
		module app.ui.widget;
		import domain.user; /+
		       ^^^^^^^^^^^ [warn]: Module `app.ui.widget` in layer `app.ui` imports `domain.user` from the higher layer `domain`. +/
		import app.ui.button;
		import app.core; /+
		       ^^^^^^^^ [warn]: Module `app.ui.widget` in layer `app.ui` imports `app.core` from the higher layer `app`. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module domain.model;
		static foreach (i; 0 .. (() { import app.ui; return 1; })()) {} /+
		                                     ^^^^^^ [warn]: Module `domain.model` in layer `domain` imports `app.ui` from the higher layer `app`. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = layeringConfig("app,domain");

	assertAnalyzerWarnings(q{
		module domain.model;
		static foreach (i; 0 .. (() { import domain.other; return 1; })()) {}
	}c, sac);
}
