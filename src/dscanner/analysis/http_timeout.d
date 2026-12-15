module dscanner.analysis.http_timeout;

import dscanner.analysis.base;
import dscanner.analysis.source_range : findIdentifier;
import std.algorithm.searching : any, canFind, startsWith;
import std.format : format;

private static immutable curlModules = [["std", "net", "curl"]];
private static immutable vibeModules = [["vibe", "http", "client"], ["vibe", "d"], ["vibe", "vibe"]];

private struct HttpCall
{
	string name;
	size_t argumentsWithConnection;
	immutable string[][] enablingModules;
}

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
	HttpCall("byLine", 4, curlModules),
	HttpCall("byChunk", 3, curlModules),
	HttpCall("byLineAsync", 5, curlModules),
	HttpCall("byChunkAsync", 4, curlModules),
	HttpCall("requestHTTP", 4, vibeModules),
	HttpCall("connectHTTP", 4, vibeModules),
];

private bool isEnabledBy(const string[][] importedModules, immutable string[][] enablingModules)
{
	return enablingModules.any!(enabling => importedModules.any!(imported => enabling.startsWith(imported)));
}

private bool isCallWithoutConnection(const string[][] importedModules, string name, size_t argumentCount)
{
	return httpCalls.canFind!(call => call.name == name && argumentCount < call.argumentsWithConnection
			&& importedModules.isEnabledBy(call.enablingModules));
}

/**
 * Checks for HTTP requests made without a way to set a timeout.
 *
 * Names like `get` are too common to match alone, so a family only applies when the module imports it,
 * in any form and anywhere in the file (an import of `std` or `std.net` counts for `std.net.curl`).
 * A call is reported when it has fewer arguments than `argumentsWithConnection`, the position of the
 * `conn` parameter in `std.net.curl` (checked against its signatures), or of the settings parameter in
 * vibe.d. A UFCS receiver counts as an argument unless it is a module path rooted at `std`, so
 * `cache.get(key)` is indistinguishable from `get(cache, key)` and stays quiet.
 *
 * The `std.net.curl` byLineAsync and byChunkAsync overloads that take `postData` supply `conn` one
 * argument later; they are checked against the shorter overload. vibe.d has overloads
 * `requestHTTP(url, requester, settings)` and `connectHTTP(url, settings)` that supply settings earlier,
 * which are reported. Calls through an `HTTP()` object, such as `http.operationTimeout = ...`, are
 * out of scope.
 */
extern (C++) class HttpTimeoutCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"http_timeout_check";

	enum string KEY = "dscanner.suspicious.http_timeout";
	enum string MESSAGE = "HTTP request `%s` has no timeout; pass a connection or settings object with one.";

	extern (D) this(string fileName)
	{
		super(fileName);
	}

	private string[][] importedModules;

	override void visit(AST.Module mod)
	{
		auto collector = new ImportedModuleCollector!AST;
		mod.accept(collector);
		importedModules = collector.modules;
		super.visit(mod);
	}

	override void visit(AST.CallExp call)
	{
		const name = calleeName(call.e1);
		const argumentCount = (call.arguments ? call.arguments.length : 0) + receiverArgumentCount(call.e1);
		if (isCallWithoutConnection(importedModules, name, argumentCount))
		{
			const token = findIdentifier(source, call.e1.loc.fileOffset, name);
			addErrorMessage([token.start, token.end], KEY, format!MESSAGE(name));
		}
		super.visit(call);
	}

	extern (D) private static string calleeName(AST.Expression callee)
	{
		if (auto identifier = callee.isIdentifierExp())
			return identifier.ident.toString().idup;
		if (auto access = callee.isDotIdExp())
			return access.ident.toString().idup;
		if (auto templated = callee.isDotTemplateInstanceExp())
			return templated.ti.name.toString().idup;
		auto scoped = callee.isScopeExp();
		auto instance = scoped ? scoped.sds.isTemplateInstance() : null;
		return instance ? instance.name.toString().idup : null;
	}

	extern (D) private static size_t receiverArgumentCount(AST.Expression callee)
	{
		auto access = callee.isDotIdExp();
		auto templated = callee.isDotTemplateInstanceExp();
		auto receiver = access ? access.e1 : templated ? templated.e1 : null;
		return receiver && !isStdModulePath(receiver) ? 1 : 0;
	}

	extern (D) private static bool isStdModulePath(AST.Expression receiver)
	{
		for (; receiver.isDotIdExp() !is null; receiver = receiver.isDotIdExp().e1)
		{
		}
		auto root = receiver.isIdentifierExp();
		return root !is null && root.ident.toString() == "std";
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

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto page = get("http://x"); /+
			            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
			auto reply = post(url, data); /+
			             ^^^^ [warn]: HTTP request `post` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto page = "http://x".get(); /+
			                       ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
			auto reply = url.post(data); /+
			                 ^^^^ [warn]: HTTP request `post` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import std.net.curl;
		void request()
		{
			auto page = std.net.curl.get(url); /+
			                         ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
			auto typed = get!ubyte(url); /+
			             ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
			auto typedUfcs = url.get!ubyte(); /+
			                     ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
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
			auto r_put = put(url, data); /+
			             ^^^ [warn]: HTTP request `put` has no timeout; pass a connection or settings object with one. +/
			auto r_del = del(url); /+
			             ^^^ [warn]: HTTP request `del` has no timeout; pass a connection or settings object with one. +/
			auto r_patch = patch(url, data); /+
			               ^^^^^ [warn]: HTTP request `patch` has no timeout; pass a connection or settings object with one. +/
			auto r_options = options(url); /+
			                 ^^^^^^^ [warn]: HTTP request `options` has no timeout; pass a connection or settings object with one. +/
			auto r_trace = trace(url); /+
			               ^^^^^ [warn]: HTTP request `trace` has no timeout; pass a connection or settings object with one. +/
			auto r_connect = connect(url); /+
			                 ^^^^^^^ [warn]: HTTP request `connect` has no timeout; pass a connection or settings object with one. +/
			auto r_download = download(url, path); /+
			                  ^^^^^^^^ [warn]: HTTP request `download` has no timeout; pass a connection or settings object with one. +/
			auto r_upload = upload(path, url); /+
			                ^^^^^^ [warn]: HTTP request `upload` has no timeout; pass a connection or settings object with one. +/
			auto r_byLine = byLine(url); /+
			                ^^^^^^ [warn]: HTTP request `byLine` has no timeout; pass a connection or settings object with one. +/
			auto r_byChunk = byChunk(url); /+
			                 ^^^^^^^ [warn]: HTTP request `byChunk` has no timeout; pass a connection or settings object with one. +/
			auto r_byLineAsync = byLineAsync(url); /+
			                     ^^^^^^^^^^^ [warn]: HTTP request `byLineAsync` has no timeout; pass a connection or settings object with one. +/
			auto r_byChunkAsync = byChunkAsync(url); /+
			                      ^^^^^^^^^^^^ [warn]: HTTP request `byChunkAsync` has no timeout; pass a connection or settings object with one. +/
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
			requestHTTP(url, (scope req) {}, (scope res) {}); /+
			^^^^^^^^^^^ [warn]: HTTP request `requestHTTP` has no timeout; pass a connection or settings object with one. +/
			auto client = connectHTTP("host"); /+
			              ^^^^^^^^^^^ [warn]: HTTP request `connectHTTP` has no timeout; pass a connection or settings object with one. +/
			auto secure = connectHTTP("host", 443, true); /+
			              ^^^^^^^^^^^ [warn]: HTTP request `connectHTTP` has no timeout; pass a connection or settings object with one. +/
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
				            ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
			}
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
			requestHTTP(url, (scope req) {}, (scope res) {}); /+
			^^^^^^^^^^^ [warn]: HTTP request `requestHTTP` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import vibe.http;
		void request()
		{
			requestHTTP(url, (scope req) {}, (scope res) {}); /+
			^^^^^^^^^^^ [warn]: HTTP request `requestHTTP` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import vibe.d;
		void request()
		{
			requestHTTP(url, (scope req) {}, (scope res) {}); /+
			^^^^^^^^^^^ [warn]: HTTP request `requestHTTP` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());

	assertAnalyzerWarnings(q{
		import vibe.vibe;
		void request()
		{
			requestHTTP(url, (scope req) {}, (scope res) {}); /+
			^^^^^^^^^^^ [warn]: HTTP request `requestHTTP` has no timeout; pass a connection or settings object with one. +/
		}
	}c, enabledConfig());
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
