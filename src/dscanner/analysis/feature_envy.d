module dscanner.analysis.feature_envy;

import dscanner.analysis.base;
import std.algorithm : canFind;
import std.format : format;

/// Checks for methods that use another object's members more than their own: the behaviour belongs on that object
extern (C++) class FeatureEnvyCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"feature_envy_check";

	enum string KEY = "dscanner.style.feature_envy";
	enum string MESSAGE = "`%s` uses `%s` %s times and its own members %s times; move it to `%s`'s type.";

	private size_t minAccesses;
	private size_t ratio;
	private string[] ignoredTypes;
	private string[][] fieldScopes;
	private Usage* usage;

	extern (D) this(string fileName, bool skipTests = false, int minAccesses = 5, int ratio = 2, string ignoredTypes = "")
	{
		import std.algorithm.iteration : filter, map, splitter;
		import std.array : array;
		import std.string : strip;

		super(fileName, skipTests);
		this.minAccesses = minAccesses;
		this.ratio = ratio;
		this.ignoredTypes = ignoredTypes.splitter(',').map!strip.filter!"a.length".array;
	}

	override void visit(AST.ClassDeclaration classDeclaration)
	{
		withFields(classDeclaration, { super.visit(classDeclaration); });
	}

	override void visit(AST.StructDeclaration structDeclaration)
	{
		withFields(structDeclaration, { super.visit(structDeclaration); });
	}

	extern (D) private void withFields(AST.AggregateDeclaration aggregate, scope void delegate() visitMembers)
	{
		string[] fields;
		collectFields(aggregate.members, fields);
		fieldScopes ~= fields;
		auto outerUsage = usage;
		usage = null;
		visitMembers();
		usage = outerUsage;
		fieldScopes = fieldScopes[0 .. $ - 1];
	}

	extern (D) private static void collectFields(AST.Dsymbols* symbols, ref string[] fields)
	{
		if (symbols is null)
		{
			return;
		}

		foreach (symbol; (*symbols)[])
		{
			if (auto variable = symbol.isVarDeclaration())
			{
				fields ~= variable.ident.toString().idup;
			}
			else if (auto attribute = symbol.isAttribDeclaration())
			{
				collectFields(attribute.decl, fields);
			}
		}
	}

	override void visit(AST.FuncDeclaration method)
	{
		const isMethod = fieldScopes.length > 0 && usage is null && method.ident !is null;

		if (!isMethod)
		{
			return super.visit(method);
		}

		Usage methodUsage;
		auto functionType = method.type ? method.type.isTypeFunction() : null;

		if (functionType && functionType.parameterList.parameters)
		{
			foreach (parameter; (*functionType.parameterList.parameters)[])
			{
				if (parameter.ident)
				{
					methodUsage.variables[parameter.ident.toString().idup] = typeName(parameter.type);
		}
			}
				}

		usage = &methodUsage;
		super.visit(method);
		usage = null;
		report(method, methodUsage);
	}

	override void visit(AST.VarDeclaration variable)
	{
		if (usage !is null)
		{
			usage.variables[variable.ident.toString().idup] = typeName(variable.type);
		}

		super.visit(variable);
	}

	override void visit(AST.DotIdExp access)
	{
		auto owner = access.e1.isIdentifierExp();

		if (usage !is null && access.e1.isThisExp())
		{
			usage.own++;
		}
		else if (usage !is null && owner !is null)
		{
			countForeign(owner.ident.toString().idup);
		}

		super.visit(access);
	}

	/// A method that fills a variable and returns it is building that value, not envying it
	override void visit(AST.ReturnStatement returnStatement)
	{
		auto returned = returnStatement.exp ? returnStatement.exp.isIdentifierExp() : null;

		if (usage !is null && returned !is null)
		{
			usage.built ~= returned.ident.toString().idup;
		}

		super.visit(returnStatement);
	}

	override void visit(AST.IdentifierExp identifier)
	{
		if (usage !is null && fieldScopes[$ - 1].canFind(identifier.ident.toString()))
		{
			usage.own++;
		}

		super.visit(identifier);
	}

	extern (D) private void countForeign(string name)
	{
		const isOwnField = fieldScopes[$ - 1].canFind(name);
		auto type = name in usage.variables;

		if (!isOwnField && type !is null && !isIgnored(*type))
		{
			usage.foreign[name]++;
		}
	}

	extern (D) private void report(AST.FuncDeclaration method, ref Usage methodUsage)
	{
		foreach (name, count; methodUsage.foreign)
		{
			const isEnvious = count >= minAccesses && count > methodUsage.own * ratio && !methodUsage.built.canFind(name);

			if (isEnvious)
			{
				addErrorMessage(nameRange(method), KEY,
					MESSAGE.format(method.ident.toString(), name, count, methodUsage.own, name));
			}
		}
	}

	/// Ignoring a template such as `Nullable` also ignores its instances, like `Nullable!Cursor`
	extern (D) private bool isIgnored(string type)
	{
		import std.algorithm.searching : findSplitBefore;

		return ignoredTypes.canFind(type.findSplitBefore("!")[0]);
	}

	/// The declared type without its qualifiers, or null for an inferred `auto` type
	extern (D) private static string typeName(AST.Type type)
	{
		import std.algorithm.searching : startsWith;
		import std.string : fromStringz;

		if (type is null)
		{
			return null;
		}

		string name = type.toChars().fromStringz.idup;

		foreach (qualifier; ["const(", "immutable(", "inout(", "shared("])
		{
			if (name.startsWith(qualifier) && name[$ - 1] == ')')
			{
				name = name[qualifier.length .. $ - 1];
		}
			}

		return name;
	}

	private static struct Usage
	{
		string[string] variables;
		size_t[string] foreign;
		size_t own;
		string[] built;
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.feature_envy_check = Check.enabled;

	assertAnalyzerWarnings(q{
		class Invoice
		{
			int discount;
			int total(Order order)
			{
				return order.price * order.quantity - discount + order.shipping + order.tax - discount;
			}
		}
		int total(Order order)
		{
			return order.price * order.quantity + order.shipping + order.tax + order.fee;
		}
		class Printer
		{
			void print()
			{
				writeln(Clock.currTime, std.stdio.stdout, Format.a, Format.b, Format.c);
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Invoice
		{
			int discount;
			int total(Order order) /+
			    ^^^^^ [warn]: `total` uses `order` 5 times and its own members 1 times; move it to `order`'s type. +/
			{
				auto base = order.price * order.quantity;
				return base + order.shipping + order.tax + order.fee - discount;
			}
			int fee() /+
			    ^^^ [warn]: `fee` uses `order` 5 times and its own members 0 times; move it to `order`'s type. +/
			{
				auto order = currentOrder();
				return order.a + order.b + order.c + order.d + order.e;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct RuleTemplate
		{
			string path;
			Rule rpcRule(string name)
			{
				Rule rule;
				rule.name = name;
				rule.method = "POST";
				rule.path = path;
				rule.mime = "application/json";
				rule.handler = name;
				return rule;
			}
		}
	}c, sac);

	sac.feature_envy_ignored_types = "Json, Bson";

	assertAnalyzerWarnings(q{
		class Validator
		{
			bool matches(Json data, const Bson document)
			{
				return data.type && data.length && data.keys && data.values && data.front
					&& document.a && document.b && document.c && document.d && document.e;
			}
			int total(Order order) /+
			    ^^^^^ [warn]: `total` uses `order` 5 times and its own members 0 times; move it to `order`'s type. +/
			{
				Json json;
				return order.a + order.b + order.c + order.d + order.e + json.x + json.y + json.z + json.w + json.v;
			}
		}
	}c, sac);

	sac.feature_envy_ignored_types = "Nullable";

	assertAnalyzerWarnings(q{
		class Pager
		{
			int page(Nullable!Cursor cursor, const Nullable!(Cursor) previous)
			{
				return cursor.isNull + cursor.get + cursor.a + cursor.b + cursor.c
					+ previous.isNull + previous.get + previous.a + previous.b + previous.c;
			}
		}
	}c, sac);

	stderr.writeln("Unittest for FeatureEnvyCheck passed.");
}
