module dscanner.analysis.http_timeout;

import dscanner.analysis.base;
import dscanner.analysis.source_range : findIdentifier;
import std.algorithm.searching : canFind, startsWith;
import std.format : format;

private static immutable curlModules = [["std", "net", "curl"]];
private static immutable vibeModules = [["vibe", "http", "client"], ["vibe", "d"], ["vibe", "vibe"]];

private struct HttpCall
{
	string name;
	size_t argumentsWithConnection;
	immutable string[][] enablingModules;
	bool ufcsNeedsStringReceiver;
}

// Overloads with postData take conn one slot later. Match the shortest overload to avoid false positives.
private static immutable httpCalls = [
	HttpCall("get", 2, curlModules),
	HttpCall("post", 3, curlModules),
	HttpCall("put", 3, curlModules),
	HttpCall("del", 2, curlModules),
	HttpCall("patch", 3, curlModules),
	HttpCall("options", 2, curlModules),
	HttpCall("trace", 2, curlModules),
	HttpCall("connect", 2, curlModules),
	HttpCall("download", 3, curlModules),
	HttpCall("upload", 3, curlModules),
	HttpCall("byLine", 4, curlModules, ufcsNeedsStringReceiver: true),
	HttpCall("byChunk", 3, curlModules, ufcsNeedsStringReceiver: true),
	HttpCall("byLineAsync", 5, curlModules),
	HttpCall("byChunkAsync", 4, curlModules),
	HttpCall("requestHTTP", 4, vibeModules),
	HttpCall("connectHTTP", 4, vibeModules),
];

private struct HttpCallCatalog
{
	static bool isCallWithoutConnection(const string[][] importedModules, string name, size_t argumentCount)
	{
		foreach (call; httpCalls)
		{
			if (call.name == name && argumentCount < call.argumentsWithConnection
				&& isEnabledBy(importedModules, call.enablingModules))
			{
				return true;
			}
		}

		return false;
	}

	static bool isEnabledBy(const string[][] importedModules, immutable string[][] enablingModules)
	{
		foreach (enabling; enablingModules)
		{
			if (importsPrefix(importedModules, enabling))
			{
				return true;
			}
		}

		return false;
	}

	static bool importsPrefix(const string[][] importedModules, const string[] enabling)
	{
		foreach (imported; importedModules)
		{
			if (enabling.startsWith(imported))
			{
				return true;
			}
		}

		return false;
	}

	static bool needsStringReceiver(string name)
	{
		foreach (call; httpCalls)
		{
			if (call.name == name && call.ufcsNeedsStringReceiver)
			{
				return true;
			}
		}

		return false;
	}
}

/// Checks imported curl and vibe.d calls for a connection or settings argument that can supply a timeout.
extern (C++) final class HttpTimeoutCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"http_timeout_check";

	enum string KEY = "dscanner.suspicious.http_timeout";
	enum string MESSAGE = "HTTP request `%s` has no timeout; pass a connection or settings object with one.";

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	string[][] importedModules;
	ImportAliases!AST imports;

	override void visit(AST.Module mod)
	{
		auto collector = new ImportedModuleCollector!AST;
		mod.accept(collector);
		importedModules = collector.modules;
		imports.collect(mod);
		super.visit(mod);
	}

	override void visitFuncBody(AST.FuncDeclaration func)
	{
		auto outerImports = imports;
		imports = imports.withFunction(func);
		super.visitFuncBody(func);
		imports = outerImports;
	}

	override void visit(AST.CallExp call)
	{
		const writtenName = calleeName(call.e1);
		const name = imports.renames.get(writtenName, writtenName);
		auto receiver = HttpReceiver.receiverOf(call.e1);
		const hasReceiverArgument = receiver && !HttpReceiver.isModulePath(receiver, imports.modules, importedModules);
		const argumentCount = (call.arguments ? call.arguments.length : 0) + hasReceiverArgument;
		const isLocalFile = hasReceiverArgument && !receiver.isStringExp() && HttpCallCatalog.needsStringReceiver(name);

		if (!isLocalFile && !HttpReceiver.hasConnectionLabel(call)
			&& HttpCallCatalog.isCallWithoutConnection(importedModules, name, argumentCount))
		{
			auto calleeExpression = call.e1;
			const token = findIdentifier(source, calleeExpression.loc.fileOffset, writtenName);
			addErrorMessage([token.start, token.end], KEY, format!MESSAGE(name));
		}

		super.visit(call);
	}

	private extern (D) static struct HttpReceiver
	{
		static bool hasConnectionLabel(AST.CallExp call)
		{
			foreach (label; call.names ? (*call.names)[] : null)
			{
				if (label.name !is null && (label.name.toString() == "conn" || label.name.toString() == "settings"))
				{
					return true;
				}
			}

			return false;
		}

		static AST.Expression receiverOf(AST.Expression callee)
		{
			auto access = callee.isDotIdExp();
			auto templated = callee.isDotTemplateInstanceExp();
			return access ? access.e1 : templated ? templated.e1 : null;
		}

		static bool isModulePath(AST.Expression receiver, string[] aliases, string[][] importedModules)
		{
			auto rootExpression = receiver;

			while (auto access = rootExpression.isDotIdExp())
			{
				rootExpression = access.e1;
			}

			auto root = rootExpression.isIdentifierExp();

			if (root is null)
			{
				return false;
			}

			const rootName = root.ident.toString();

			if (rootName == "std" || aliases.canFind(rootName))
			{
				return true;
			}

			foreach (imported; importedModules)
			{
				if (imported[0] == rootName)
				{
					return true;
				}
			}

			return false;
		}
	}
}

version (unittest)
{
	private auto enabledConfig()
	{
		import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;

		StaticAnalysisConfig config = disabledConfig();
		config.http_timeout_check = Check.enabled;
		return config;
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto page = get("http://x"); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
			auto reply = post(url, data); /+
			             ^^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("post"),
	), enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto page = "http://x".get(); /+
			                       ^^^ [warn]: %s +/
			auto reply = url.post(data); /+
			                 ^^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("get"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("post"),
	), enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto page = std.net.curl.get(url); /+
			                         ^^^ [warn]: %s +/
			auto typed = get!ubyte(url); /+
			             ^^^ [warn]: %s +/
			auto typedUfcs = url.get!ubyte(); /+
			                     ^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("get"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("get"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("get"),
	), enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto r_put = put(url, data); /+
			             ^^^ [warn]: %s +/
			auto r_del = del(url); /+
			             ^^^ [warn]: %s +/
			auto r_patch = patch(url, data); /+
			               ^^^^^ [warn]: %s +/
			auto r_options = options(url); /+
			                 ^^^^^^^ [warn]: %s +/
			auto r_trace = trace(url); /+
			               ^^^^^ [warn]: %s +/
			auto r_connect = connect(url); /+
			                 ^^^^^^^ [warn]: %s +/
			auto r_download = download(url, path); /+
			                  ^^^^^^^^ [warn]: %s +/
			auto r_upload = upload(path, url); /+
			                ^^^^^^ [warn]: %s +/
			auto r_byLine = byLine(url); /+
			                ^^^^^^ [warn]: %s +/
			auto r_byChunk = byChunk(url); /+
			                 ^^^^^^^ [warn]: %s +/
			auto r_byLineAsync = byLineAsync(url); /+
			                     ^^^^^^^^^^^ [warn]: %s +/
			auto r_byChunkAsync = byChunkAsync(url); /+
			                      ^^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("put"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("del"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("patch"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("options"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("trace"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("connect"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("download"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("upload"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("byLine"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("byChunk"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("byLineAsync"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("byChunkAsync"),
	), enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		import vibe.http.client;
		void request()
		{
			requestHTTP(url, (scope req) {}, (scope res) {}); /+
			^^^^^^^^^^^ [warn]: %s +/
			auto client = connectHTTP("host"); /+
			              ^^^^^^^^^^^ [warn]: %s +/
			auto secure = connectHTTP("host", 443, true); /+
			              ^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("requestHTTP"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("connectHTTP"),
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("connectHTTP"),
	), enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto page = get(url); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net;
		void request()
		{
			auto page = get(url); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std;
		void request()
		{
			auto page = get(url); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import curl = std.net.curl;
		void request()
		{
			auto page = get(url); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl : get;
		void request()
		{
			auto page = get(url); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		static import std.net.curl;
		void request()
		{
			auto page = get(url); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		public import std.net.curl;
		void request()
		{
			auto page = get(url); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.stdio, std.net.curl;
		void request()
		{
			auto page = get(url); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		void request()
		{
			import std.net.curl;
			auto page = get(url); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		void request()
		{
			auto page = get(url); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
		}
		version (linux)
		{
			import std.net.curl;
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		struct Client
		{
			void request()
			{
				auto page = get(url); /+
				            ^^^ [warn]: %s +/
			}
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("get"),
	), enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		import vibe.http.client;
		void request()
		{
			requestHTTP(url, (scope req) {}, (scope res) {}); /+
			^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("requestHTTP"),
	), enabledConfig());

	assertAnalyzerWarnings(q{
		import vibe.http;
		void request()
		{
			requestHTTP(url, (scope req) {}, (scope res) {}); /+
			^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("requestHTTP"),
	), enabledConfig());

	assertAnalyzerWarnings(q{
		import vibe.d;
		void request()
		{
			requestHTTP(url, (scope req) {}, (scope res) {}); /+
			^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("requestHTTP"),
	), enabledConfig());

	assertAnalyzerWarnings(q{
		import vibe.vibe;
		void request()
		{
			requestHTTP(url, (scope req) {}, (scope res) {}); /+
			^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("requestHTTP"),
	), enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		void request()
		{
			auto page = get("http://x");
			auto reply = post(url, data);
			requestHTTP(url, (scope req) {}, (scope res) {});
			auto client = connectHTTP("host");
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.stdio;
		void request()
		{
			auto page = get("http://x");
			auto reply = post(url, data);
			auto client = connectHTTP("host");
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.isemail;
		string get(string url) { return url; }
		void request()
		{
			auto page = get("http://x");
			auto reply = "x".get();
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.netfoo;
		import std.net.curlish;
		import stdx;
		void request()
		{
			auto page = get("http://x");
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl.extra;
		void request()
		{
			auto page = get("http://x");
		}
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto page = get(url, HTTP());
			auto reply = post(url, data, HTTP());
			auto stored = put(url, data, HTTP());
			del(url, HTTP());
			auto patched = patch(url, data, HTTP());
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto allowed = options(url, HTTP());
			auto traced = trace(url, HTTP());
			auto joined = connect(url, HTTP());
			download(url, path, HTTP());
			upload(path, url, HTTP());
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto lines = byLine(url, No.keepTerminator, '\n', HTTP());
			auto chunks = byChunk(url, 1024, HTTP());
			auto asyncLines = byLineAsync(url, No.keepTerminator, '\n', 10, HTTP());
			auto asyncChunks = byChunkAsync(url, 1024, 10, HTTP());
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto page = url.get(HTTP());
			auto reply = url.post(data, HTTP());
			auto ftp = std.net.curl.get(url, FTP());
			auto typed = get!ubyte(url, HTTP());
			auto lines = url.byLine(No.keepTerminator, '\n', HTTP());
		}
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import vibe.http.client;
		void request()
		{
			requestHTTP(url, (scope req) {}, (scope res) {}, settings);
			auto client = connectHTTP("host", 443, true, settings);
			requestHTTP(url, (scope req) {}, (scope res) {}, new HTTPClientSettings);
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import vibe.d;
		void request()
		{
			url.requestHTTP((scope req) {}, (scope res) {}, settings);
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import vibe.core.log;
		void request()
		{
			requestHTTP(url, (scope req) {});
			auto client = connectHTTP("host");
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			requestHTTP(url, (scope req) {});
			auto client = connectHTTP("host");
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import vibe.http.client;
		void request()
		{
			auto page = get("http://x");
			auto reply = post(url, data);
		}
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto text = "get(url) and post(url, data)";
			static assert("get(url)".length == 8);
			auto page = `post(url)`;
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto value = cache.get(key);
			auto other = registry.get(key, fallback);
			auto copy = fetch(url);
			auto field = client.get;
			auto hosted = getter(url);
			auto lower = Get(url);
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto page = get;
			auto fn = &get;
			auto alias_ = post;
		}
	}c, enabledConfig());
}

unittest
{
	import dscanner.analysis.helpers : analyzerWarningCount;

	alias warningCount = analyzerWarningCount!HttpTimeoutCheck;
	enum fileName = "http_timeout_skip_tests.d";

	enum code = "import std.net.curl; unittest { get(\"https://example.org\"); }";
	assert(warningCount(fileName, code, TestCode.skip) == 0);
	assert(warningCount(fileName, code, TestCode.analyse) == 1);
	assert(warningCount(fileName, "import std.net.curl; void f() { get(\"https://example.org\"); }",
		TestCode.skip) == 1);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import dmd.astcodegen : ASTCodegen;

	assertAnalyzerWarnings(q{
		import curl = std.net.curl;
		void request()
		{
			auto page = curl.get("https://example.org"); /+
			                 ^^^ [warn]: %s +/
			auto secured = curl.get("https://example.org", HTTP());
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("get"),
	), enabledConfig());

	assertAnalyzerWarnings(q{
		import vibe.http.client;
		void request()
		{
			auto client = vibe.http.client.connectHTTP("localhost", 443, true); /+
			                               ^^^^^^^^^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("connectHTTP"),
	), enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl : fetch = get;
		void request()
		{
			auto page = fetch("https://example.org"); /+
			            ^^^^^ [warn]: %s +/
			auto secured = fetch("https://example.org", HTTP());
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("get"),
	), enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request(HTTP conn)
		{
			auto lines = byLine("https://example.org", conn: conn);
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		import std.stdio;
		void request(File file)
		{
			foreach (line; file.byLine()) {}
			foreach (chunk; file.byChunk(4096)) {}
			foreach (line; "https://example.org".byLine()) {} /+
			                                     ^^^^^^ [warn]: %s +/
		}
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("byLine"),
	), enabledConfig());

	assertAnalyzerWarnings(q{
		void request()
		{
			auto page = fetch("http://x"); /+
			            ^^^^^ [warn]: %s +/
		}
		import std.net.curl : fetch = get;
	}c.format(
		HttpTimeoutCheck!ASTCodegen.MESSAGE.format("get"),
	), enabledConfig());

	assertAnalyzerWarnings(q{
		void load() { import std.net.curl : fetch = get; }
		int fetch(string s) { return 1; }
		void use() { fetch("local"); }
	}c, enabledConfig());
}
