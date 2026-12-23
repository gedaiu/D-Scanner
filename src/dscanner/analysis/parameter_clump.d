module dscanner.analysis.parameter_clump;

import dscanner.analysis.base;
import std.algorithm : canFind, setIntersection, sort, uniq;
import std.array : array;
import std.format : format;

/// Checks for parameter groups that travel together and for runs of same-typed primitives: both are value objects in hiding
extern (C++) final class ParameterClumpCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"parameter_clump_check";

	enum string KEY = "dscanner.style.parameter_clump";
	enum string CLUMP_MESSAGE = "Parameters (%-(%s, %)) also travel together in %-(`%s`%|, %); group "
		~ "them into a value type.";
	enum string PRIMITIVE_MESSAGE = "`%s` takes %s `%s` parameters; group the ones that belong together "
		~ "into a value type.";

	Signature[] signatures;
	string[][] callbackShapes;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse, int minClumpSize = 3,
		int minSamePrimitive = 3)
	{
		super(fileName, testCode);
		thresholds.minClumpSize = minClumpSize;
		thresholds.minSamePrimitive = minSamePrimitive;
	}

	override void visit(AST.Module moduleDeclaration)
	{
		super.visit(moduleDeclaration);
		import std.array : appender;

		auto free = appender!(Signature[])();

		foreach (signature; signatures)
		{
			if (!callbackShapes.canFind(ParameterSignature.typeShape(signature.parameters)))
			{
				free.put(signature);
			}
		}

		auto freeSignatures = free.data;

		foreach (signature; freeSignatures)
		{
			RepeatedParameters(this).reportClump(signature, freeSignatures);
		}
	}

	/// A function or delegate alias fixes the parameters of every function that fills it
	override void visit(AST.AliasDeclaration aliasDeclaration)
	{
		auto callbackType = aliasDeclaration.type ? ParameterSignature.callbackFunctionType(aliasDeclaration.type)
			: null;

		if (callbackType !is null)
		{
			callbackShapes ~= ParameterSignature.typeShape(ParameterSignature.parametersOf(callbackType));
		}

		super.visit(aliasDeclaration);
	}

	override void visit(AST.FuncDeclaration function_)
	{
		auto functionType = function_.type ? function_.type.isTypeFunction() : null;

		if (function_.ident !is null && functionType !is null)
		{
			RepeatedParameters(this).record(function_, functionType);
		}

		super.visit(function_);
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
	}

	private static struct ClumpThresholds
	{
		size_t minClumpSize;
		size_t minSamePrimitive;
	}

	ClumpThresholds thresholds;

	private extern (D) static struct ParameterSignature
	{
		static Parameter[] parametersOf(AST.TypeFunction functionType)
		{
			import std.string : fromStringz;

			Parameter[] parameters;

			parameters.reserve(functionType.parameterList.parameters
				? functionType.parameterList.parameters.length : 0);

			foreach (parameter; functionType.parameterList.parameters
				? (*functionType.parameterList.parameters)[] : null)
			{
				if (parameter.type !is null)
				{
					parameters ~= Parameter(parameter.ident ? parameter.ident.toString().idup : "",
						parameter.type.toChars().fromStringz.idup);
			}
				}

			return parameters;
		}

		static AST.TypeFunction callbackFunctionType(AST.Type type)
		{
			auto pointer = type.isTypePointer();

			if (pointer !is null && pointer.next !is null)
			{
				return pointer.next.isTypeFunction();
			}

			auto delegate_ = type.isTypeDelegate();
			return delegate_ !is null && delegate_.next !is null ? delegate_.next.isTypeFunction() : null;
		}

		static bool containsClump(Signature signature, Parameter[] clump)
		{
			foreach (parameter; clump)
			{
				if (!signature.parameters.canFind(parameter))
				{
					return false;
				}
			}

			return true;
		}

		static string[] typeShape(Parameter[] parameters)
		{
			auto types = new string[parameters.length];

			foreach (index, parameter; parameters)
			{
				types[index] = parameter.type;
			}

			types.sort();
			return types;
		}
	}

	private extern (D) static struct RepeatedParameters
	{
		ParameterClumpCheck analyzer;

		void record(AST.FuncDeclaration function_, AST.TypeFunction functionType)
		{
			import std.array : appender;

			auto named = appender!(Parameter[])();

			foreach (parameter; ParameterSignature.parametersOf(functionType))
			{
				if (parameter.name.length > 0)
				{
					named.put(parameter);
				}
			}

			auto signature = Signature(function_.ident.toString().idup, analyzer.nameRange(function_),
				named.data.sort.array);
			analyzer.signatures ~= signature;
			reportSamePrimitives(signature);
		}

		void reportSamePrimitives(Signature signature)
		{
			size_t[string] counts;

			foreach (parameter; signature.parameters)
			{
				if (isPrimitive(parameter.type))
				{
					counts[parameter.type]++;
				}
			}

			foreach (type; counts.keys.sort)
			{
				const sameTyped = counts[type];

				if (sameTyped >= analyzer.thresholds.minSamePrimitive)
				{
					analyzer.addErrorMessage(signature.range, KEY,
						PRIMITIVE_MESSAGE.format(signature.name, sameTyped, type));
				}
			}
		}

		/// Reports the largest group this function shares with others, naming every function that shares it
		void reportClump(Signature signature, Signature[] candidates)
		{
			import std.array : appender;

			Parameter[] largest;
			bool foundClump;

			foreach (other; candidates)
			{
				if (signature.name == other.name)
				{
					continue;
				}

				auto common = setIntersection(signature.parameters, other.parameters).array;

				if (common.length >= analyzer.thresholds.minClumpSize
					&& (!foundClump || common.length > largest.length))
				{
					largest = common;
					foundClump = true;
				}
			}

			if (!foundClump)
			{
				return;
			}

			auto names = appender!(string[])();

			foreach (other; candidates)
			{
				if (other.name != signature.name && ParameterSignature.containsClump(other, largest))
				{
					names.put(other.name);
				}
			}

			auto parameters = new string[largest.length];

			foreach (index, parameter; largest)
			{
				parameters[index] = parameter.name;
			}

			auto partnerNames = names.data;
			analyzer.addErrorMessage(signature.range, KEY, CLUMP_MESSAGE.format(parameters, partnerNames.sort.uniq));
		}
	}
}

private bool isPrimitive(string type)
{
	static immutable primitives = ["bool", "byte", "ubyte", "short", "ushort", "int", "uint", "long", "ulong",
		"float", "double", "real", "char", "wchar", "dchar", "string", "wstring", "dstring", "size_t"];
	return primitives.canFind(type);
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.stdio : stderr;
	import dmd.astcodegen : ASTCodegen;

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
		     ^^^^^^^ [warn]: %s +/
		void reconnect(Protocol protocol, string host, ushort port, int retries) {} /+
		     ^^^^^^^^^ [warn]: %s +/
		class Client
		{
			void open(ushort port, Protocol protocol, string host) {} /+
			     ^^^^ [warn]: %s +/
		}
		void close(string host, ushort port, Timeout protocol) {}
	}c.format(
		ParameterClumpCheck!ASTCodegen.CLUMP_MESSAGE.format(["host", "port", "protocol"], ["open", "reconnect"]),
		ParameterClumpCheck!ASTCodegen.CLUMP_MESSAGE.format(["host", "port", "protocol"], ["connect", "open"]),
		ParameterClumpCheck!ASTCodegen.CLUMP_MESSAGE.format(["host", "port", "protocol"], ["connect", "reconnect"]),
	), sac);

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
		     ^^^^^^^ [warn]: %s +/
		void reconnect(ushort port, string host) {} /+
		     ^^^^^^^^^ [warn]: %s +/
		void resize(int width, int height) {} /+
		     ^^^^^^ [warn]: `resize` takes 2 `int` parameters; group the ones that belong together into a value type. +/
	}c.format(
		ParameterClumpCheck!ASTCodegen.CLUMP_MESSAGE.format(["host", "port"], ["reconnect"]),
		ParameterClumpCheck!ASTCodegen.CLUMP_MESSAGE.format(["host", "port"], ["connect"]),
	), sac);

	stderr.writeln("Unittest for ParameterClumpCheck passed.");
}
