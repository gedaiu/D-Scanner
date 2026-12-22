module dscanner.analysis.parameter_clump;

import dscanner.analysis.base;
import std.algorithm : canFind, count, filter, map, maxElement, setIntersection, sort, uniq;
import std.array : array;
import std.format : format;

/// Checks for parameter groups that travel together and for runs of same-typed primitives: both are value objects in hiding
extern (C++) class ParameterClumpCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"parameter_clump_check";

	enum string KEY = "dscanner.style.parameter_clump";
	enum string CLUMP_MESSAGE = "Parameters (%-(%s, %)) also travel together in %-(`%s`%|, %); group them into a value type.";
	enum string PRIMITIVE_MESSAGE = "`%s` takes %s `%s` parameters; group the ones that belong together into a value type.";

	private size_t minClumpSize;
	private size_t minSamePrimitive;
	private Signature[] signatures;
	private string[][] callbackShapes;

	extern (D) this(string fileName, bool skipTests = false, int minClumpSize = 3, int minSamePrimitive = 3)
	{
		super(fileName, skipTests);
		this.minClumpSize = minClumpSize;
		this.minSamePrimitive = minSamePrimitive;
	}

	override void visit(AST.Module moduleDeclaration)
	{
		super.visit(moduleDeclaration);
		auto freeSignatures = signatures.filter!(signature => !callbackShapes.canFind(signature.typeShape)).array;

		foreach (signature; freeSignatures)
		{
			reportClump(signature, freeSignatures);
		}
	}

	/// A function or delegate alias fixes the parameters of every function that fills it
	override void visit(AST.AliasDeclaration aliasDeclaration)
	{
		auto callbackType = aliasDeclaration.type ? callbackFunctionType(aliasDeclaration.type) : null;

		if (callbackType !is null)
		{
			callbackShapes ~= parametersOf(callbackType).map!(parameter => parameter.type).array.sort.array;
		}

		super.visit(aliasDeclaration);
	}

	override void visit(AST.FuncDeclaration function_)
	{
		auto functionType = function_.type ? function_.type.isTypeFunction() : null;

		if (function_.ident !is null && functionType !is null)
		{
			record(function_, functionType);
		}

		super.visit(function_);
	}

	extern (D) private void record(AST.FuncDeclaration function_, AST.TypeFunction functionType)
	{
		auto named = parametersOf(functionType).filter!(parameter => parameter.name.length > 0).array;
		auto signature = Signature(function_.ident.toString().idup, nameRange(function_), named.sort.array);
		signatures ~= signature;
		reportSamePrimitives(signature);
	}

	extern (D) private static Parameter[] parametersOf(AST.TypeFunction functionType)
	{
		import std.string : fromStringz;

		Parameter[] parameters;

		foreach (parameter; functionType.parameterList.parameters ? (*functionType.parameterList.parameters)[] : null)
		{
			if (parameter.type !is null)
			{
				parameters ~= Parameter(parameter.ident ? parameter.ident.toString().idup : "",
					parameter.type.toChars().fromStringz.idup);
		}
			}

		return parameters;
	}

	extern (D) private static AST.TypeFunction callbackFunctionType(AST.Type type)
	{
		auto pointer = type.isTypePointer();

		if (pointer !is null && pointer.next !is null)
		{
			return pointer.next.isTypeFunction();
		}

		auto delegate_ = type.isTypeDelegate();
		return delegate_ !is null && delegate_.next !is null ? delegate_.next.isTypeFunction() : null;
	}

	extern (D) private void reportSamePrimitives(Signature signature)
	{
		auto primitiveTypes = signature.parameters.map!(parameter => parameter.type).filter!isPrimitive.array.sort.uniq;

		foreach (type; primitiveTypes)
		{
			const sameTyped = signature.parameters.count!(parameter => parameter.type == type);

			if (sameTyped >= minSamePrimitive)
			{
				addErrorMessage(signature.range, KEY, PRIMITIVE_MESSAGE.format(signature.name, sameTyped, type));
			}
		}
	}

	/// Reports the largest group this function shares with others, naming every function that shares it
	extern (D) private void reportClump(Signature signature, Signature[] candidates)
	{
		auto shared_ = candidates
			.filter!(other => other.name != signature.name)
			.map!(other => setIntersection(signature.parameters, other.parameters).array)
			.filter!(common => common.length >= minClumpSize)
			.array;

		if (shared_.length == 0)
		{
			return;
		}

		auto largest = shared_.maxElement!(common => common.length);
		auto partners = candidates
			.filter!(other => other.name != signature.name && largest.all!(parameter => other.parameters.canFind(parameter)))
			.map!(other => other.name).array.sort.uniq.array;
		addErrorMessage(signature.range, KEY, CLUMP_MESSAGE.format(largest.map!(parameter => parameter.name), partners));
	}

	private static struct Parameter
	{
		string name;
		string type;

		int opCmp(const Parameter other) const
		{
			import std.typecons : tuple;

			return tuple(name, type).opCmp(tuple(other.name, other.type));
		}
	}

	private static struct Signature
	{
		string name;
		size_t[2] range;
		Parameter[] parameters;

		extern (D) string[] typeShape() const
		{
			return parameters.map!(parameter => parameter.type.idup).array.sort.array;
		}
	}
}

private bool isPrimitive(string type)
{
	static immutable primitives = ["bool", "byte", "ubyte", "short", "ushort", "int", "uint", "long", "ulong",
		"float", "double", "real", "char", "wchar", "dchar", "string", "wstring", "dstring", "size_t"];
	return primitives.canFind(type);
}

private bool all(alias predicate, Range)(Range range)
{
	import std.algorithm : all;

	return range.all!predicate;
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.parameter_clump_check = Check.enabled;

	assertAnalyzerWarnings(q{
		void connect(string host, ushort port) {}
		void reconnect(string host, ushort port) {}
		void draw(int x, double y, string label) {}
		void render(Canvas canvas) {}
		void parse(Json value, Path path, Options options) {}
		void parse(Bson value, Path path, Options options) {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void connect(string host, ushort port, Protocol protocol) {} /+
		     ^^^^^^^ [warn]: Parameters (host, port, protocol) also travel together in `open`, `reconnect`; group them into a value type. +/
		void reconnect(Protocol protocol, string host, ushort port, int retries) {} /+
		     ^^^^^^^^^ [warn]: Parameters (host, port, protocol) also travel together in `connect`, `open`; group them into a value type. +/
		class Client
		{
			void open(ushort port, Protocol protocol, string host) {} /+
			     ^^^^ [warn]: Parameters (host, port, protocol) also travel together in `connect`, `reconnect`; group them into a value type. +/
		}
		void close(string host, ushort port, Timeout protocol) {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void move(int x, int y, int z) {} /+
		     ^^^^ [warn]: `move` takes 3 `int` parameters; group the ones that belong together into a value type. +/
		void label(string text, string font, int size) {}
		void scale(Vector x, Vector y, Vector z) {}
	}c, sac);

	assertAnalyzerWarnings(q{
		alias Translator = void function(ref Builder output, Field field, Bson value);
		alias Visitor = void delegate(Node node, Path path, Scope scope_);
		void equality(ref Builder output, Field field, Bson value) {}
		void notEqual(ref Builder output, Field field, Bson value) {}
		void enter(Node node, Path path, Scope scope_) {}
		void leave(Node node, Path path, Scope scope_) {}
	}c, sac);

	sac.parameter_clump_min_size = 2;
	sac.parameter_clump_min_same_primitive = 2;

	assertAnalyzerWarnings(q{
		void connect(string host, ushort port) {} /+
		     ^^^^^^^ [warn]: Parameters (host, port) also travel together in `reconnect`; group them into a value type. +/
		void reconnect(ushort port, string host) {} /+
		     ^^^^^^^^^ [warn]: Parameters (host, port) also travel together in `connect`; group them into a value type. +/
		void resize(int width, int height) {} /+
		     ^^^^^^ [warn]: `resize` takes 2 `int` parameters; group the ones that belong together into a value type. +/
	}c, sac);

	stderr.writeln("Unittest for ParameterClumpCheck passed.");
}
