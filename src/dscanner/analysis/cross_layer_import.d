module dscanner.analysis.cross_layer_import;

import dscanner.analysis.base;
import std.algorithm : all, any, filter, map, sort, startsWith;
import std.array : array, join, split;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;

/// Enforces the module layering declared in a layers.json: a layer imports only what its entry lists
extern (C++) class CrossLayerImportCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"cross_layer_import_check";

	enum string KEY = "dscanner.style.cross_layer_import";
	enum string FORBIDDEN_IMPORT_MESSAGE = "`%s` may not import `%s`. Its layers.json entry allows: %s.";
	enum string UNLISTED_MESSAGE = "`%s` has no entry in layers.json, so it may import nothing. Give it one, or move the code into a module that has one.";

	private Layers layers;
	private LayerScope moduleScope;
	private bool isGoverned;
	private uint testDepth;

	extern (D) this(string fileName, bool skipTests = false, string layersFile = "")
	{
		super(fileName, skipTests);
		layers = loadLayers(layersFile.length ? layersFile : findLayersFile(fileName));
	}

	override void visit(AST.Module moduleDeclaration)
	{
		if (moduleDeclaration.md !is null)
		{
			const moduleName = moduleDeclaration.md.toString().idup;
			isGoverned = layers.packageOf(moduleName).length > 0;
			moduleScope = isGoverned ? layers.scopeFor(moduleName) : LayerScope.init;
		}

		super.visit(moduleDeclaration);
	}

	override void visit(AST.UnitTestDeclaration unitTest)
	{
		testDepth++;
		super.visit(unitTest);
		testDepth--;
	}

	override void visit(AST.ConditionalDeclaration conditional)
	{
		auto versionCondition = conditional.condition ? conditional.condition.isVersionCondition() : null;
		const isTestOnly = versionCondition && versionCondition.ident && versionCondition.ident.toString() == "unittest";
		testDepth += isTestOnly;
		visitDeclarations(conditional.decl);
		testDepth -= isTestOnly;
		visitDeclarations(conditional.elsedecl);
	}

	extern (D) private void visitDeclarations(AST.Dsymbols* declarations)
	{
		if (declarations)
		{
			foreach (declaration; (*declarations)[])
			{
				declaration.accept(this);
		}
			}
	}

	override void visit(AST.Import imported)
	{
		import dscanner.analysis.source_range : qualifiedNameEnd;

		if (!isGoverned)
		{
			return;
		}

		string[] path;

		foreach (package_; imported.packages)
		{
			path ~= package_.toString().idup;
		}

		const target = (path ~ imported.id.toString().idup).join(".");
		const message = violationMessage(target);

		if (message.length)
		{
			addErrorMessage([imported.loc.fileOffset, qualifiedNameEnd(source, imported.loc.fileOffset)], KEY, message);
		}
	}

	extern (D) private string violationMessage(string target)
	{
		if (!layers.isFirstParty(target))
		{
			return null;
		}

		if (moduleScope.layer is null)
		{
			return UNLISTED_MESSAGE.format(moduleScope.moduleName);
		}

		auto allowed = moduleScope.allowed(testDepth > 0);

		if (isWithin(target, moduleScope.layer) || allowed.any!(entry => isWithin(target, entry)))
		{
			return null;
		}

		return FORBIDDEN_IMPORT_MESSAGE.format(moduleScope.layer, target, allowed.length ? allowed.join(", ") : "nothing");
	}
}

/// One layer's permissions: what it may import, and what its tests may also import
struct LayerEntry
{
	string[] imports;
	string[] tests;
}

/// The layer a module belongs to, with each `*` bound to the module's own segment
struct LayerScope
{
	string moduleName;
	string layer;
	LayerEntry entry;

	string[] allowed(bool inTest) const
	{
		return (entry.imports ~ (inTest ? entry.tests : [])).dup;
	}
}

/// The parsed layers.json: package roots, each mapping layer patterns to their entries
struct Layers
{
	LayerEntry[string][string] packages;

	/// The governed package root containing `moduleName`, or null
	string packageOf(string moduleName) const
	{
		foreach (root; packages.byKey)
		{
			if (isWithin(moduleName, root))
			{
				return root;
		}
			}

		return null;
	}

	bool isFirstParty(string target) const
	{
		return packageOf(target).length > 0;
	}

	/// The most specific pattern matching the module: most segments, then fewest stars
	LayerScope scopeFor(string moduleName) const
	{
		const entries = packages[packageOf(moduleName)];
		auto moduleSegments = moduleName.split(".");
		auto matching = entries.keys.filter!(pattern => segmentsMatch(pattern.split("."), moduleSegments)).array;

		if (matching.length == 0)
		{
			return LayerScope(moduleName);
		}

		auto best = matching.sort!((a, b) => specificity(a) > specificity(b)).front;
		return LayerScope(moduleName, boundLayer(best, moduleSegments), LayerEntry(entries[best].imports.dup, entries[best].tests.dup));
	}
}

private bool segmentsMatch(string[] patternSegments, string[] moduleSegments)
{
	if (patternSegments.length > moduleSegments.length)
	{
		return false;
	}

	foreach (index, segment; patternSegments)
	{
		if (segment != "*" && segment != moduleSegments[index])
		{
			return false;
	}
		}

	return true;
}

private long specificity(string pattern)
{
	auto segments = pattern.split(".");
	return segments.length * 1000 - segments.filter!(segment => segment == "*").array.length;
}

private string boundLayer(string pattern, string[] moduleSegments)
{
	auto segments = pattern.split(".");

	foreach (index, ref segment; segments)
	{
		if (segment == "*")
		{
			segment = moduleSegments[index];
	}
		}

	return segments.join(".");
}

/// True when `name` is the module or package `base`, or sits underneath it
bool isWithin(string name, string base)
{
	return name == base || name.startsWith(base ~ ".");
}

/// The nearest layers.json above `fileName`, or null
string findLayersFile(string fileName)
{
	import std.file : exists;
	import std.path : absolutePath, buildPath, dirName;

	auto directory = fileName.absolutePath.dirName;

	while (true)
	{
		const candidate = buildPath(directory, "layers.json");

		if (candidate.exists)
		{
			return candidate;
		}

		const parent = directory.dirName;

		if (parent == directory)
		{
			return null;
		}

		directory = parent;
	}
}

private Layers loadLayers(string file)
{
	import std.file : readText;

	__gshared Layers[string] cache;

	if (file is null)
	{
		return Layers.init;
	}

	if (auto cached = file in cache)
	{
		return *cached;
	}

	return cache[file] = parseLayers(readText(file), file);
}

/// Parses layers.json, throwing on any shape that would silently check less than it says
Layers parseLayers(string json, string file = "layers.json")
{
	import std.exception : enforce;

	auto document = parseJSON(json);
	enforce(document.type == JSONType.object, file ~ ": expected an object at the top level");
	auto unknownKeys = document.object.keys.filter!(key => key != "layers").array;
	enforce(unknownKeys.length == 0, format!"%s: unknown top-level key(s) %-(%s, %); only `layers` is read"(file, unknownKeys));

	Layers layers;
	auto packages = "layers" in document.object;

	if (packages is null)
	{
		return layers;
	}

	enforce(packages.type == JSONType.object, file ~ ": `layers` must map package roots to their layers");

	foreach (root, entries; packages.object)
	{
		enforce(entries.type == JSONType.object, format!"%s: `layers.%s` must map module patterns to entries"(file, root));
		LayerEntry[string] parsed;

		foreach (pattern, entry; entries.object)
		{
			parsed[pattern] = parseEntry(entry, format!"%s: `layers.%s.%s`"(file, root, pattern));
		}

		layers.packages[root] = parsed;
	}

	return layers;
}

private LayerEntry parseEntry(JSONValue entry, string where)
{
	import std.exception : enforce;

	if (entry.type == JSONType.array)
	{
		return LayerEntry(stringList(entry, where));
	}

	enforce(entry.type == JSONType.object, where ~ " must be a list, or an object with `imports`/`tests`");
	auto unknownKeys = entry.object.keys.filter!(key => key != "imports" && key != "tests").array;
	enforce(unknownKeys.length == 0, format!"%s has unknown key(s) %-(%s, %)"(where, unknownKeys));

	auto imports = "imports" in entry.object;
	auto tests = "tests" in entry.object;
	return LayerEntry(imports ? stringList(*imports, where ~ ".imports") : null,
		tests ? stringList(*tests, where ~ ".tests") : null);
}

private string[] stringList(JSONValue list, string where)
{
	import std.exception : enforce;

	enforce(list.type == JSONType.array && list.array.all!(item => item.type == JSONType.string),
		where ~ " must be a list of module names");
	return list.array.map!(item => item.str).array;
}

unittest
{
	import std.exception : assertThrown;

	assertThrown(parseLayers(`[]`));
	assertThrown(parseLayers(`{"layer": {}}`));
	assertThrown(parseLayers(`{"layers": {"app": []}}`));
	assertThrown(parseLayers(`{"layers": {"app": {"app.web": "app.core"}}}`));
	assertThrown(parseLayers(`{"layers": {"app": {"app.web": {"import": []}}}}`));
	assertThrown(parseLayers(`{"layers": {"app": {"app.web": [1]}}}`));
	assertThrown(parseLayers(`{"layers": {"app": {"app.web": {"tests": "app.mock"}}}}`));

	const layers = parseLayers(`{"layers": {"app": {
		"app.core": [],
		"app.jobs.*": ["app.core"],
		"app.jobs.lib": ["app.core", "app.shared"],
		"app.web": {"imports": ["app.core"], "tests": ["app.mock"]}
	}}}`);

	assert(layers.packageOf("app.web.routes") == "app");
	assert(layers.packageOf("application.web") is null);
	assert(layers.scopeFor("app.jobs.lib.queue") == LayerScope("app.jobs.lib.queue", "app.jobs.lib", LayerEntry(["app.core", "app.shared"])));
	assert(layers.scopeFor("app.jobs.review.score").layer == "app.jobs.review");
	assert(layers.scopeFor("app.cli").layer is null);
	assert(layers.scopeFor("app.web.routes").allowed(true) == ["app.core", "app.mock"]);
	assert(layers.scopeFor("app.web.routes").allowed(false) == ["app.core"]);
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.file : deleteme, remove, write;
	import std.stdio : stderr;

	const layersFile = deleteme ~ "-layers.json";
	write(layersFile, `{"layers": {"app": {
		"app.core": [],
		"app.jobs.*": ["app.core"],
		"app.web": {"imports": ["app.core"], "tests": ["app.mock"]}
	}}}`);
	scope (exit)
		remove(layersFile);

	StaticAnalysisConfig sac = disabledConfig();
	sac.cross_layer_import_check = Check.enabled;
	sac.layers_file = layersFile;

	assertAnalyzerWarnings(q{
		module other.tool;
		import app.web;
		import std.stdio;
	}c, sac);

	assertAnalyzerWarnings(q{
		module app.web.routes;
		import app.core.model;
		import app.web.views;
		import std.stdio;
		import vibe.http.server;
		import app.jobs.review; /+
		       ^^^^^^^^^^^^^^^ [warn]: `app.web` may not import `app.jobs.review`. Its layers.json entry allows: app.core. +/
		unittest
		{
			import app.mock.store;
		}
		version (unittest) import app.mock.clock;
		void handler()
		{
			import app.mock.store; /+
			       ^^^^^^^^^^^^^^ [warn]: `app.web` may not import `app.mock.store`. Its layers.json entry allows: app.core. +/
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		module app.jobs.review.score;
		import app.jobs.review.rules;
		import app.core;
		import app.jobs.merge; /+
		       ^^^^^^^^^^^^^^ [warn]: `app.jobs.review` may not import `app.jobs.merge`. Its layers.json entry allows: app.core. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		module app.core.model;
		import app.web; /+
		       ^^^^^^^ [warn]: `app.core` may not import `app.web`. Its layers.json entry allows: nothing. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		module app.cli;
		import std.stdio;
		import app.core; /+
		       ^^^^^^^^ [warn]: `app.cli` has no entry in layers.json, so it may import nothing. Give it one, or move the code into a module that has one. +/
	}c, sac);

	stderr.writeln("Unittest for CrossLayerImportCheck passed.");
}
