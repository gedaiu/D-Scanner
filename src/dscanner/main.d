//          Copyright Brian Schott (Hackerpilot) 2012.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.main;

import dparse.lexer;
import dparse.parser;
import dparse.rollback_allocator;
import std.algorithm;
import std.array;
import std.conv;
import std.experimental.lexer;
import std.file;
import std.functional : toDelegate;
import std.getopt;
import std.path;
import std.range;
import std.stdio;
import std.string : chomp, splitLines;

import dscanner.highlighter;
import dscanner.stats;
import dscanner.ctags;
import dscanner.etags;
import dscanner.astprinter;
import dscanner.imports;
import dscanner.outliner;
import dscanner.symbol_finder;
import dscanner.analysis.run;
import dscanner.analysis.config;
import dscanner.analysis.config_reference : CATEGORIES, CHECKS_FOLDER, categoryPage,
	referenceText = configReference, withReference;
import dscanner.analysis.config_yaml : iniConfigToYaml, parseYamlConfig, toYaml, yamlDefaultConfig;
import dscanner.analysis.autofix : listAutofixes;
import dscanner.analysis.cross_layer_import : LayersFileException;
import dscanner.dscanner_version;
import dscanner.utils;

import inifiled;

import dsymbol.modulecache;

private struct CommandLineOptions
{
	bool autofix;
	bool sloc;
	bool highlight;
	bool ctags;
	bool etags;
	bool etagsAll;
	bool help;
	bool tokenCount;
	bool syntaxCheck;
	bool ast;
	bool imports;
	bool recursiveImports;
	bool muffin;
	bool outline;
	bool tokenDump;
	bool styleCheck;
	bool defaultConfig;
	bool convertConfig;
	bool configReference;
	bool report;
	bool skipTests;
	bool applySingleFixes;
	string theme;
	string resolveMessage;
	string reportFormat;
	string reportFile;
	string symbolName;
	string configLocation;
	string[] importPaths;
	string[] excludePaths;
	bool printVersion;
	bool explore;
	bool verbose;
	string errorFormat;

	static string[] sourceArguments(string[] args, string[] excludePaths)
	{
		auto expanded = expandArgs(args);

		if (!excludePaths.length)
		{
			return expanded;
		}

		bool isIncluded(string argument)
		{
			foreach (path; excludePaths)
			{
				if (argument.isSubpathOf(path))
				{
					return false;
				}
			}

			return true;
		}

		import std.array : appender;

		auto included = appender!(string[]);
		included.put(expanded[0]);

		foreach (argument; args[1 .. $])
		{
			if (isIncluded(argument))
			{
				included.put(argument);
			}
		}

		return included.data;
	}
}

version (unittest)
	void main()
{
}

else
	int main(string[] commandLine)
{
	auto args = commandLine;

	if (args.length == 2 && args[1].startsWith("@"))
	{
		args = args[0] ~ readText(args[1][1 .. $]).chomp.splitLines;
	}

	CommandLineOptions options;

	try
	{
		// dfmt off
		getopt(args, std.getopt.config.caseSensitive,
				"sloc|l", &options.sloc,
				"highlight", &options.highlight,
				"theme", &options.theme,
				"ctags|c", &options.ctags,
				"help|h", &options.help,
				"etags|e", &options.etags,
				"etagsAll", &options.etagsAll,
				"tokenCount|t", &options.tokenCount,
				"syntaxCheck|s", &options.syntaxCheck,
				"ast|xml", &options.ast,
				"imports|i", &options.imports,
				"recursiveImports", &options.recursiveImports,
				"outline|o", &options.outline,
				"tokenDump", &options.tokenDump,
				"styleCheck|S", &options.styleCheck,
				"defaultConfig", &options.defaultConfig,
				"convertConfig", &options.convertConfig,
				"configReference", &options.configReference,
				"declaration|d", &options.symbolName,
				"config", &options.configLocation,
				"report", &options.report,
				"reportFormat", &options.reportFormat,
				"reportFile", &options.reportFile,
				"resolveMessage", &options.resolveMessage,
				"applySingle", &options.applySingleFixes,
				"I", &options.importPaths,
				"exclude", &options.excludePaths,
				"version", &options.printVersion,
				"muffinButton", &options.muffin,
				"explore", &options.explore,
				"skipTests", &options.skipTests,
				"errorFormat|f", &options.errorFormat,
				"verbose|v", &options.verbose
				);
		//dfmt on
	}
	catch (ConvException e)
	{
		stderr.writeln(e.msg);
		return 1;
	}
	catch (GetOptException e)
	{
		stderr.writeln(e.msg);
		return 1;
	}

	{
		static if (__VERSION__ >= 2_101)
			import std.logger : sharedLog, LogLevel;
		else
			import std.experimental.logger : globalLogLevel, LogLevel;

		// Only verbose mode shows dsymbol's non-error messages, such as unresolved import paths.
		static if (__VERSION__ >= 2_101)
			(cast() sharedLog).logLevel = options.verbose ? LogLevel.all : LogLevel.error;
		else
			globalLogLevel = options.verbose ? LogLevel.all : LogLevel.error;
	}

	if (options.muffin)
	{
		stdout.writeln(`       ___________
    __(#*O 0** @%*)__
  _(%*o#*O%*0 #O#%##@)_
 (*#@%#o*@ #o%O*%@ #o #)
 \=====================/
  |I|I|I|I|I|I|I|I|I|I|
  |I|I|I|I|I|I|I|I|I|I|
  |I|I|I|I|I|I|I|I|I|I|
  |I|I|I|I|I|I|I|I|I|I|`);
		return 0;
	}

	if (options.explore)
	{
		stdout.writeln("D-Scanner: Scanning...");
		stderr.writeln("D-Scanner: No new astronomical objects discovered.");
		return 1;
	}

	if (options.help)
	{
		printHelp(args[0]);
		return 0;
	}

	if (options.printVersion)
	{
		writeln(DSCANNER_VERSION);
		return 0;
	}

	const command = args.length > 1 ? args[1] : "";
	bool needsProjectConfig = command == "lint";
	const hasCommand = needsProjectConfig || command == "fix";

	if (hasCommand)
	{
		args = args[0] ~ args[2 .. $];
		options.styleCheck |= needsProjectConfig;
		options.autofix |= command == "fix";
	}

	if (options.reportFormat.length || options.reportFile.length)
	{
		options.report = true;
	}

	const selections = [options.sloc, options.highlight, options.ctags, options.tokenCount,
			options.syntaxCheck, options.ast, options.imports, options.outline, options.tokenDump, options.styleCheck,
			options.defaultConfig, options.convertConfig, options.configReference, options.report, options.autofix,
			options.resolveMessage.length,
			options.symbolName !is null, options.etags, options.etagsAll, options.recursiveImports,
	];
	size_t optionCount;

	foreach (selection; selections)
	{
		optionCount += selection != 0;
	}

	if (optionCount > 1)
	{
		stderr.writeln("Too many options specified");
		return 1;
	}

	if (optionCount < 1 && args.length > 1)
	{
		printHelp(args[0]);
		return 1;
	}

	if (optionCount < 1)
	{
		options.styleCheck = true;
		needsProjectConfig = true;
	}

	if ((hasCommand || needsProjectConfig) && !options.errorFormat.length)
	{
		options.errorFormat = "pretty";
	}

	if (needsProjectConfig && options.configLocation is null && tryFindConfigurationLocation() is null)
	{
		stderr.writefln("No dscanner.yaml or dscanner.ini found in %s or any of its parent folders.", getcwd());
		return 1;
	}

	return runCommand(options, args, CommandLineOptions.sourceArguments(args, options.excludePaths));
}

private int runCommand(CommandLineOptions options, string[] args, string[] expandedArgs)
{
	void doNothing(string, size_t, size_t, string, bool)
	{
	}

	if (!options.errorFormat.length)
	{
		options.errorFormat = defaultErrorFormat;
	}
	else if (auto errorFormatSuppl = options.errorFormat in errorFormatMap)
	{
		options.errorFormat = (*errorFormatSuppl)
			// support some basic formatting things so it's easier for the user to type these
			.replace("\\x1B", "\x1B")
			.replace("\\033", "\x1B")
			.replace("\\r", "\r")
			.replace("\\n", "\n")
			.replace("\\t", "\t");
	}

	auto absImportPaths = new string[options.importPaths.length];

	foreach (index, path; options.importPaths)
	{
		absImportPaths[index] = absoluteNormalizedPath(path);
	}

	ModuleCache moduleCache;

	if (absImportPaths.length)
	{
		moduleCache.addImportPaths(absImportPaths);
	}

	// --report implies --styleCheck
	if (options.report)
	{
		options.styleCheck = true;
	}

	if (options.defaultConfig)
	{
		string s = buildPath(dirName(getConfigurationLocation()), CONFIG_FILE_NAMES[0]);
		mkdirRecurse(dirName(s));
		writeln("Writing default config file to ", s);
		std.file.write(s, toYaml(yamlDefaultConfig()));
		return 0;
	}

	if (options.convertConfig)
	{
		return ConfigurationFiles.convertIniConfig(options.configLocation) ? 0 : 1;
	}

	if (options.configReference && args.length > 1)
	{
		std.file.write(args[1], withReference(readText(args[1])));
		const folder = buildPath(dirName(args[1]), CHECKS_FOLDER);
		mkdirRecurse(folder);

		foreach (category; CATEGORIES)
		{
			std.file.write(buildPath(folder, category.file ~ ".md"), categoryPage(category));
		}

		return 0;
	}

	if (options.configReference)
	{
		writeln(referenceText());
		return 0;
	}

	immutable usingStdin = args.length == 1;

	StringCache cache = StringCache(StringCache.defaultBucketCount);

	int printLexerOutput()
	{
		ubyte[] bytes = usingStdin ? readStdin() : readFile(args[1]);
		LexerConfig config;
		config.stringBehavior = StringBehavior.source;

		if (options.highlight)
		{
			auto tokens = byToken(bytes, config, &cache);
			dscanner.highlighter.highlight(tokens, args.length == 1 ? "stdin" : args[1], options.theme);
			return 0;
		}

		auto tokens = getTokensForParser(bytes, config, &cache);
		writeln(
				"text                    \tblank\tindex\tline\tcolumn\ttype\tcomment\ttrailingComment");

		foreach (token; tokens)
		{
			writefln("<<%20s>>\t%b\t%d\t%d\t%d\t%d\t%s\t%s",
					token.text is null ? str(token.type) : token.text,
					token.text is null,
					token.index,
					token.line,
					token.column,
					token.type,
					token.comment,
					token.trailingComment);
		}

		return 0;
	}

	if (options.tokenDump || options.highlight)
	{
		return printLexerOutput();
	}

	if (options.symbolName !is null)
	{
		stdout.findDeclarationOf(options.symbolName, expandedArgs);
		return 0;
	}

	if (options.ctags)
	{
		stdout.printCtags(expandedArgs);
		return 0;
	}

	if (options.etags || options.etagsAll)
	{
		stdout.printEtags(options.etagsAll ? TagVisibility.exposed : TagVisibility.hidden, expandedArgs);
		return 0;
	}

	int runAnalysis()
	{
		auto config = defaultStaticAnalysisConfig();
		string s = options.configLocation is null ? getConfigurationLocation() : options.configLocation;

		try
		{
			if (s.exists())
			{
				config = ConfigurationFiles.readConfigFile(s);
			}
		}
		catch (Exception error)
		{
			stderr.writeln(error.msg);
			return 1;
		}

		if (options.skipTests)
		{
			config.enabled2SkipTests;
		}

		if (options.autofix)
		{
			return .autofix(AnalysisInputs(expandedArgs, config), options.errorFormat,
				options.applySingleFixes ? SingleFix.apply : SingleFix.prompt) ? 1 : 0;
		}

		if (options.resolveMessage.length)
		{
			listAutofixes(config, options.resolveMessage, usingStdin ? InputSource.standardInput : InputSource.file,
				usingStdin ? "stdin" : args[1]);
			return 0;
		}

		if (!options.report)
		{
			return analyze(AnalysisInputs(expandedArgs, config), options.errorFormat) ? 1 : 0;
		}

		switch (options.reportFormat)
		{
			default:
				stderr.writeln("Unknown report format specified, using dscanner format");
				goto case;
			case "":
			case "dscanner":
				generateReport(AnalysisInputs(expandedArgs, config), options.reportFile);
				break;
			case "sonarQubeGenericIssueData":
				generateSonarQubeGenericIssueDataReport(AnalysisInputs(expandedArgs, config), options.reportFile);
				break;
		}

		return 0;
	}

	if (options.styleCheck || options.autofix || options.resolveMessage.length)
	{
		try
		{
			return runAnalysis();
		}
		catch (LayersFileException error)
		{
			stderr.writeln(error.msg);
			return 1;
		}
	}

	if (options.syntaxCheck)
	{
		return .syntaxCheck(usingStdin ? ["stdin"] : expandedArgs, options.errorFormat) ? 1 : 0;
	}

	ulong printCount(string name, ubyte[] bytes)
	{
		LexerConfig config;
		config.stringBehavior = StringBehavior.source;
		auto tokens = byToken(bytes, config, &cache);
		return options.tokenCount ? printTokenCount(stdout, name, tokens) : printLineCount(stdout, name, tokens);
	}

	if ((options.sloc || options.tokenCount) && usingStdin)
	{
		cast(void) printCount("stdin", readStdin());
		return 0;
	}

	if (options.sloc || options.tokenCount)
	{
		ulong count;

		foreach (fileName; expandedArgs)
		{
			count += printCount(fileName, readFile(fileName));
		}

		writefln("total:\t%d", count);
		return 0;
	}

	if (options.imports || options.recursiveImports)
	{
		printImports(usingStdin ? InputSource.standardInput : InputSource.file, args, options.importPaths,
			options.recursiveImports ? ImportTraversal.recursive : ImportTraversal.direct);
		return 0;
	}

	if (!options.ast && !options.outline)
	{
		return 0;
	}

	string fileName = usingStdin ? "stdin" : args[1];
	LexerConfig config;
	config.fileName = fileName;
	config.stringBehavior = StringBehavior.source;
	auto tokens = getTokensForParser(usingStdin ? readStdin()
			: readFile(args[1]), config, &cache);
	RollbackAllocator rba;
	auto mod = parseModule(tokens, fileName, &rba, toDelegate(&doNothing));

	if (options.ast)
	{
		auto printer = new XMLPrinter;
		printer.output = stdout;
		printer.visit(mod);
		return 0;
	}

	auto outliner = new Outliner(stdout);
	outliner.visit(mod);

	return 0;
}

/// Prints command usage using the executable's invocation name.
void printHelp(string programName)
{
	stdout.writefln(`
    Usage: %1$s <options>

Lint every D file under the current folder, using the dscanner.ini from the
current folder or one of its parents:
    %1$s

Human-readable output:
    %1$s lint <options> <files...>

Interactively fixing issues
    %1$s fix [--applySingle] <files...>

Parsable outputs:
    %1$s -S <options> <files...>
    %1$s --report <options> <files...>

Options:
    --help, -h
        Prints this help message

    --version
        Prints the program version

    --sloc <file | directory>..., -l <file | directory>...
        Prints the number of logical lines of code in the given
        source files. If no files are specified, input is read from stdin.

    --tokenCount <file | directory>..., -t <file | directory>...
        Prints the number of tokens in the given source files. If no files are
        specified, input is read from stdin.

    --tokenDump <file>
        Dump token information from the lexer. This option is mostly useful for
        developing D-Scanner or its supporting libraries itself. You probably
        dont't want to use this, and this feature may be removed in the future.

    --highlight <file>
        Syntax-highlight the given source file. The resulting HTML will be
        written to standard output. If no file is specified, input is read
        from stdin.

    --imports <file>, -i <file>
        Prints modules imported by the given source file. If no files are
        specified, input is read from stdin. Combine with "-I" arguments to
        resolve import locations.

    --recursiveImports <file>
        Similar to "--imports", but lists imports of imports recursively.

    -I <directory>
        Specify that the given directory should be searched for imported
        modules. This option can be passed multiple times to specify multiple
        directories.

    --exclude <file | directory>..., <file | directory>
        Specify files or directories that will be ignored by D-Scanner.

    --syntaxCheck <file>, -s <file>
        Lexes and parses sourceFile, printing the line and column number of
        any syntax errors to stdout. One error or warning is printed per line,
        and formatted according to the pattern passed to "--errorFormat".
        If no files are specified, input is read from stdin. %1$s will exit
        with a status code of zero if no errors are found, 1 otherwise.

    --styleCheck|S <file | directory>..., <file | directory>...
        Lexes and parses sourceFiles, printing the line and column number of
        any static analysis check failures stdout. One error or warning is
        printed per line, and formatted according to the pattern passed to
        "--errorFormat". %1$s will exit with a status code of zero if no
        warnings or errors are found, 1 otherwise.

    --errorFormat|f <pattern>
        Format errors produced by the style/syntax checkers. The default
        value for the pattern is: "%2$s".

        Supported placeholders are:
        - {filepath}: file path, usually relative to CWD
        - {line}: start line number, 1-based
        - {endLine}: end line number, 1-based, inclusive
        - {column}: start column on start line, 1-based, in bytes
        - {endColumn}: end column on end line, 1-based, in bytes, exclusive
        - {startIndex}: start file byte offset, 0-based
        - {endIndex}: end file byte offset, 0-based
        - {type}: "error" or "warn", uppercase variants: {Type}, {TYPE},
        - {type2}: "error" or "warning", uppercase variants: {Type2}, {TYPE2}
        - {message}: human readable message such as "Variable c is never used."
        - {name}: D-Scanner check name such as "unused_variable_check"
        - {context}: "\n<source code>\n  ^^^^^ here"
        - {supplemental}: for supplemental messages, each one formatted using
                          this same format string, tab indented, type = "hint".

        For compatibility with other tools, the following strings may be
        specified as shorthand aliases:

        %3$(-f %1$s -> %2$s` ~ '\n' ~ `        %)

        When calling "%1$s lint" for human readable output, "pretty"
        is used by default.

    --ctags <file | directory>..., -c <file | directory>...
        Generates ctags information from the given source code file. Note that
        ctags information requires a filename, so stdin cannot be used in place
        of a filename.

    --etags <file | directory>..., -e <file | directory>...
        Generates etags information from the given source code file. Note that
        etags information requires a filename, so stdin cannot be used in place
        of a filename.

    --etagsAll <file | directory>...
        Same as --etags except private and package declarations are tagged too.

    --ast <file> | --xml <file>
        Generates an XML representation of the source files abstract syntax
        tree. If no files are specified, input is read from stdin.

    --declaration <symbolName> <file | directory>...,
    -d <symbolName> <file | directory>...
        Find the location where symbolName is declared. This should be more
        accurate than "grep". Searches the given files and directories, or the
        current working directory if none are specified.

    --report <file | directory>...
        Generate a static analysis report in JSON format. Implies --styleCheck,
        however the exit code will still be zero if errors or warnings are
        found.

    --reportFile <file>
        Write report into file instead of STDOUT.

    --reportFormat <dscanner | sonarQubeGenericIssueData>...
        Specifies the format of the generated report.

    --config <file>
        Use the given configuration file instead of the default located in
        $HOME/.config/dscanner/dscanner.ini

    --defaultConfig
        Generates a default dscanner.yaml for the static analysis checks, next
        to the configuration file in use.

    --configReference <file>
        Prints the reference of every dscanner.yaml setting as Markdown. With
        a file, such as README.md, rewrites the part of that file between its
        config-reference marker lines and the files in docs/checks beside it.

    --convertConfig
        Writes a dscanner.yaml that behaves like the dscanner.ini of the
        current folder or of its nearest parent, next to that file. Use
        --config to convert a dscanner.ini somewhere else.

    --skipTests
        Does not analyze code in unittests. Only works if --styleCheck
        is specified.

    --applySingle
        when running "dscanner fix", automatically apply all fixes that have
        only one auto-fix.`,

    programName, defaultErrorFormat, errorFormatMap);
}

private static immutable CONFIG_FILE_NAMES = ["dscanner.yaml", "dscanner.yml", "dscanner.ini"];

private struct ConfigurationFiles
{
	/// Reads a dscanner.yaml, or a dscanner.ini when the file has another extension
	static auto readConfigFile(string path)
	{
		if ([".yaml", ".yml"].canFind(path.extension))
		{
			return parseYamlConfig(readText(path), path);
		}

		auto config = defaultStaticAnalysisConfig();
		readINIFile(config, path);
		return config;
	}

	/// Writes the dscanner.yaml of a dscanner.ini next to it, and reports whether it did
	static bool convertIniConfig(string requestedPath)
	{
		auto iniPath = requestedPath;
		auto folders = pathSplitter(getcwd()).array;

		while (iniPath is null && folders.length && !exists(buildPath(buildPath(folders), "dscanner.ini")))
		{
			folders.popBack();
		}

		if (iniPath is null && folders.length)
		{
			iniPath = buildPath(buildPath(folders), "dscanner.ini");
		}

		if (iniPath is null || !exists(iniPath))
		{
			stderr.writefln("No dscanner.ini found in %s or any of its parent folders.", getcwd());
			return false;
		}

		const yamlPath = buildPath(dirName(iniPath), CONFIG_FILE_NAMES[0]);

		if (exists(yamlPath))
		{
			stderr.writefln("%s already exists.", yamlPath);
			return false;
		}

		auto config = defaultStaticAnalysisConfig();
		readINIFile(config, iniPath);
		std.file.write(yamlPath, iniConfigToYaml(config));
		writefln("Wrote %s. It now takes precedence over %s, which you can delete.", yamlPath, iniPath);
		return true;
	}

	/// The configuration file of a folder, where a dscanner.yaml wins over a dscanner.ini, or null
	static string configFileIn(string folder)
	{
		foreach (name; CONFIG_FILE_NAMES)
		{
			if (exists(buildPath(folder, name)))
			{
				return buildPath(folder, name);
		}
			}

		return null;
	}

	/// The folder of the configuration file that is used when a project has none
	static string defaultConfigurationFolder()
	{
		import std.process : environment;
		import std.exception : enforce;

		version (useXDG)
		{
			string configDir = environment.get("XDG_CONFIG_HOME", null);

			if (configDir is null)
			{
				configDir = environment.get("HOME", null);
				enforce(configDir !is null, "Both $XDG_CONFIG_HOME and $HOME are unset");
				configDir = buildPath(configDir, ".config", "dscanner");
			}
			else
				configDir = buildPath(configDir, "dscanner");

			return configDir;
		}
		else version (Windows)
		{
			string configDir = environment.get("APPDATA", null);
			enforce(configDir !is null, "%APPDATA% is unset");
			configDir = buildPath(configDir, "dscanner");
			return configDir;
		}
	}
}

version (linux) version = useXDG;
version (BSD) version = useXDG;
version (FreeBSD) version = useXDG;
version (OpenBSD) version = useXDG;
version (NetBSD) version = useXDG;
version (DragonflyBSD) version = useXDG;
version (OSX) version = useXDG;

/// Searches the current directory and its parents for a configuration file.
string tryFindConfigurationLocation()
{
	auto path = pathSplitter(getcwd());
	string result;

	while (!path.empty)
	{
		result = ConfigurationFiles.configFileIn(buildPath(path));

		if (result !is null)
		{
			break;
		}

		path.popBack();
	}

	if (path.empty)
	{
		return null;
	}

	return result;
}

/// Returns the nearest project configuration path or the default path.
string getConfigurationLocation()
{
	immutable config = tryFindConfigurationLocation();

	if (config !is null)
	{
		return config;
	}

	return getDefaultConfigurationLocation();
}

/// Uses `dscanner.yaml` by default, or `dscanner.ini` when it is the only configuration present.
string getDefaultConfigurationLocation()
{
	const folder = ConfigurationFiles.defaultConfigurationFolder();
	const existing = ConfigurationFiles.configFileIn(folder);
	return existing is null ? buildPath(folder, CONFIG_FILE_NAMES[0]) : existing;
}
