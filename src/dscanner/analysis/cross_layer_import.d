module dscanner.analysis.cross_layer_import;

import dscanner.analysis.base;
import std.algorithm : canFind, count, sort, startsWith;
import std.array : appender, join, split;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;

/// Enforces the module layering declared in a layers.json: a layer imports only what its entry lists
extern (C++) final class CrossLayerImportCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"cross_layer_import_check";

	enum string KEY = "dscanner.style.cross_layer_import";
	enum string FORBIDDEN_IMPORT_MESSAGE = "`%s` may not import `%s`. Its layers.json entry allows: %s.";
	enum string UNLISTED_MESSAGE = "`%s` has no entry in layers.json, so it may import nothing. Give it "
		~ "one, or move the code into a module that has one.";

	enum string DISCOVERY_HINT = "\nIt was picked up as the nearest layers.json above %s. If it is not a layer "
		~ "configuration, set `cross_layer_import.layers_file` in dscanner.yaml to the one that is, or disable "
		~ "`cross_layer_import`.";

	Layers layers;
	LayerScope moduleScope;
	bool isGoverned;
	uint testDepth;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, string layersFile = "")
	{
		super(fileName, testCode);
		layers = layersFile.length
			? LayerConfiguration.loadLayers(layersFile)
			: LayerConfiguration.loadLayers(findLayersFile(fileName), DISCOVERY_HINT.format(fileName));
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
		const isTestOnly = isUnittestCondition(conditional);
		testDepth += isTestOnly;
		visitDeclarations(conditional.decl);
		testDepth -= isTestOnly;
		visitDeclarations(conditional.elsedecl);
	}

	extern (D) private void visitDeclarations(AST.Dsymbols* declarations)
	{
		if (!declarations)
		{
			return;
		}

		foreach (declaration; (*declarations)[])
		{
			declaration.accept(this);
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

		path.reserve(imported.packages.length + 1);

		foreach (package_; imported.packages)
		{
			path ~= package_.toString().idup;
		}

		const target = (path ~ imported.id.toString().idup).join(".");
		const message = LayerViolation(this).violationMessage(target);

		if (message.length)
		{
			addErrorMessage([imported.loc.fileOffset, qualifiedNameEnd(source, imported.loc.fileOffset)], KEY, message);
		}
	}

	private extern (D) static struct LayerViolation
	{
		CrossLayerImportCheck analyzer;

		string violationMessage(string target)
		{
			if (!analyzer.layers.isFirstParty(target))
			{
				return null;
			}

			if (analyzer.moduleScope.layer is null)
			{
				return UNLISTED_MESSAGE.format(analyzer.moduleScope.moduleName);
			}

			auto allowed = analyzer.moduleScope.allowed(analyzer.testDepth);

			if (isWithin(target, analyzer.moduleScope.layer) || LayerPattern.isAllowedLayer(target, allowed))
			{
				return null;
			}

			return FORBIDDEN_IMPORT_MESSAGE.format(analyzer.moduleScope.layer, target,
				allowed.length ? allowed.join(", ") : "nothing");
		}
	}
}

/// One layer's permissions: what it may import, and what its tests may also import
struct LayerEntry
{
	/// Layers available to production code.
	string[] imports;

	/// Additional layers available in tests.
	string[] tests;
}

/// The layer a module belongs to, with each `*` bound to the module's own segment
struct LayerScope
{
	/// Qualified name of the importing module.
	string moduleName;

	/// Layer selected for the importing module.
	string layer;

	/// Import permissions associated with that layer.
	LayerEntry entry;

	/// Returns the imports permitted in the current test scope.
	string[] allowed(size_t testDepth) const
	{
		return (entry.imports ~ (testDepth > 0 ? entry.tests : [])).dup;
	}
}

/// The parsed layers.json: package roots, each mapping layer patterns to their entries
struct Layers
{
	/// Layer definitions keyed by package and layer pattern.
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

	/// Tests whether the target belongs to a configured package.
	bool isFirstParty(string target) const
	{
		return packageOf(target).length > 0;
	}

	/// The most specific pattern matching the module: most segments, then fewest stars
	LayerScope scopeFor(string moduleName) const
	{
		const entries = packages[packageOf(moduleName)];
		auto moduleSegments = moduleName.split(".");
		auto matching = appender!(string[])();

		foreach (pattern; entries.keys)
		{
			if (LayerPattern.segmentsMatch(pattern.split("."), moduleSegments))
			{
				matching.put(pattern);
			}
		}

		if (matching.data.length == 0)
		{
			return LayerScope(moduleName);
		}

		auto best = matching.data.sort!((a, b) => LayerPattern.specificity(a) > LayerPattern.specificity(b)).front;
		return LayerScope(moduleName, LayerPattern.boundLayer(best, moduleSegments),
			LayerEntry(entries[best].imports.dup, entries[best].tests.dup));
	}
}

private struct LayerPattern
{
	static bool isAllowedLayer(string target, const string[] allowed)
	{
		foreach (entry; allowed)
		{
			if (isWithin(target, entry))
			{
				return true;
			}
		}

		return false;
	}

	static bool segmentsMatch(string[] patternSegments, string[] moduleSegments)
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

	static long specificity(string pattern)
	{
		auto segments = pattern.split(".");
		return segments.length * 1000 - segments.count("*");
	}

	static string boundLayer(string pattern, string[] moduleSegments)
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

/// A layers.json that can not be used, the message names the file and the reason
final class LayersFileException : Exception
{
	///
	this(string message) @safe pure nothrow
	{
		super(message);
	}
}

private struct LayerConfiguration
{
	static Layers loadLayers(string file, string failureHint = "")
	{
		import std.file : readText;
		import std.json : JSONException;

		if (file is null)
		{
			return Layers.init;
		}

		__gshared Layers[string] cache;

		if (auto cached = file in cache)
		{
			return *cached;
		}

		try
		{
			return cache[file] = parseLayers(readText(file), file);
		}
		catch (JSONException)
		{
			throw new LayersFileException(file ~ ": it is not valid JSON" ~ failureHint);
		}
		catch (Exception error)
		{
			throw new LayersFileException(error.msg ~ failureHint);
		}
	}

	static string[] unknownLayerKeys(JSONValue object, string[] allowed)
	{
		auto unknown = appender!(string[])();

		foreach (key; object.object.keys)
		{
			if (!allowed.canFind(key))
			{
				unknown.put(key);
			}
		}

		return unknown.data;
	}

	static LayerEntry parseEntry(JSONValue entry, string where)
	{
		import std.exception : enforce;

		if (entry.type == JSONType.array)
		{
			return LayerEntry(stringList(entry, where));
		}

		enforce(entry.type == JSONType.object, where ~ " must be a list, or an object with `imports`/`tests`");
		auto unknownKeys = unknownLayerKeys(entry, ["imports", "tests"]);
		enforce(unknownKeys.length == 0, format!"%s has unknown key(s) %-(%s, %)"(where, unknownKeys));

		auto imports = "imports" in entry.object;
		auto tests = "tests" in entry.object;
		return LayerEntry(imports ? stringList(*imports, where ~ ".imports") : null,
			tests ? stringList(*tests, where ~ ".tests") : null);
	}

	static string[] stringList(JSONValue list, string where)
	{
		import std.exception : enforce;

		const message = where ~ " must be a list of module names";
		enforce(list.type == JSONType.array, message);
		const items = list.array;
		auto names = new string[items.length];

		foreach (index, item; items)
		{
			enforce(item.type == JSONType.string, message);
			names[index] = item.str;
		}

		return names;
	}
}

/// Parses layers.json, throwing on any shape that would silently check less than it says
Layers parseLayers(string json, string file = "layers.json")
{
	import std.exception : enforce;

	auto document = parseJSON(json);
	enforce(document.type == JSONType.object, file ~ ": expected an object at the top level");
	auto unknownKeys = LayerConfiguration.unknownLayerKeys(document, ["layers"]);
	enforce(unknownKeys.length == 0,
		format!"%s: unknown top-level key(s) %-(%s, %); only `layers` is read"(file, unknownKeys));

	Layers layers;
	auto packages = "layers" in document.object;

	if (packages is null)
	{
		return layers;
	}

	enforce(packages.type == JSONType.object, file ~ ": `layers` must map package roots to their layers");

	void readLayer(string root, JSONValue entries)
	{
		enforce(entries.type == JSONType.object,
			format!"%s: `layers.%s` must map module patterns to entries"(file, root));
		LayerEntry[string] parsed;

		foreach (pattern, entry; entries.object)
		{
			parsed[pattern] = LayerConfiguration.parseEntry(entry, format!"%s: `layers.%s.%s`"(file, root, pattern));
		}

		layers.packages[root] = parsed;
	}

	foreach (root, entries; packages.object)
	{
		readLayer(root, entries);
	}

	return layers;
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
	assert(layers.scopeFor("app.jobs.lib.queue") == LayerScope("app.jobs.lib.queue",
		"app.jobs.lib", LayerEntry(["app.core", "app.shared"])));
	assert(layers.scopeFor("app.jobs.review.score").layer == "app.jobs.review");
	assert(layers.scopeFor("app.cli").layer is null);
	assert(layers.scopeFor("app.web.routes").allowed(1) == ["app.core", "app.mock"]);
	assert(layers.scopeFor("app.web.routes").allowed(0) == ["app.core"]);
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.file : deleteme, remove, write;
	import std.stdio : stderr;
	import dmd.astcodegen : ASTCodegen;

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
		       ^^^^^^^^^^^^^^^ [warn]: %s +/
		unittest
		{
			import app.mock.store;
		}
		version (unittest) import app.mock.clock;
		void handler()
		{
			import app.mock.store; /+
			       ^^^^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		CrossLayerImportCheck!ASTCodegen.FORBIDDEN_IMPORT_MESSAGE.format("app.web", "app.jobs.review", "app.core"),
		CrossLayerImportCheck!ASTCodegen.FORBIDDEN_IMPORT_MESSAGE.format("app.web", "app.mock.store", "app.core"),
	), sac);

	assertAnalyzerWarnings(q{
		module app.jobs.review.score;
		import app.jobs.review.rules;
		import app.core;
		import app.jobs.merge; /+
		       ^^^^^^^^^^^^^^ [warn]: %s +/
	}c.format(
		CrossLayerImportCheck!ASTCodegen.FORBIDDEN_IMPORT_MESSAGE.format("app.jobs.review",
			"app.jobs.merge", "app.core"),
	), sac);

	assertAnalyzerWarnings(q{
		module app.core.model;
		import app.web; /+
		       ^^^^^^^ [warn]: `app.core` may not import `app.web`. Its layers.json entry allows: nothing. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		module app.cli;
		import std.stdio;
		import app.core; /+
		       ^^^^^^^^ [warn]: %s +/
	}c.format(
		CrossLayerImportCheck!ASTCodegen.UNLISTED_MESSAGE.format("app.cli"),
	), sac);

	stderr.writeln("Unittest for CrossLayerImportCheck passed.");
}

/// A layers.json that is not a layer configuration fails with its name, the reason and a way out
unittest
{
	import std.exception : collectExceptionMsg;
	import std.file : deleteme, mkdirRecurse, rmdirRecurse, write;
	import std.path : buildPath;
	import dmd.astcodegen : ASTCodegen;

	const project = deleteme ~ "-layers-project";
	const dataFile = buildPath(project, "layers.json");
	const sourceFile = buildPath(project, "source", "app.d");
	mkdirRecurse(buildPath(project, "source"));
	scope (exit)
		rmdirRecurse(project);

	write(dataFile, `{"layers": {"building": {"fields": {"render_height": "height"}}}}`);

	assert(collectExceptionMsg!LayersFileException(new CrossLayerImportCheck!ASTCodegen(sourceFile))
		== dataFile ~ ": `layers.building.fields` has unknown key(s) render_height\n"
		~ "It was picked up as the nearest layers.json above " ~ sourceFile ~ ". If it is not a layer "
		~ "configuration, set `cross_layer_import.layers_file` in dscanner.yaml to the one that is, or disable "
		~ "`cross_layer_import`.");

	assert(collectExceptionMsg!LayersFileException(
		new CrossLayerImportCheck!ASTCodegen(sourceFile, TestCode.analyse, dataFile))
		== dataFile ~ ": `layers.building.fields` has unknown key(s) render_height");

	write(dataFile, `not json`);

	assert(collectExceptionMsg!LayersFileException(
		new CrossLayerImportCheck!ASTCodegen(sourceFile, TestCode.analyse, dataFile))
		== dataFile ~ ": it is not valid JSON");
}
