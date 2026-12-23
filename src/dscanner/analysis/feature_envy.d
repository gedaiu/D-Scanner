module dscanner.analysis.feature_envy;

import dscanner.analysis.base;
import std.algorithm : canFind;
import std.format : format;

/// Checks for methods that use another object's members more than their own: the behaviour belongs on that object
extern (C++) final class FeatureEnvyCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"feature_envy_check";

	enum string KEY = "dscanner.style.feature_envy";
	enum string MESSAGE = "`%s` uses `%s` %s times and its own members %s times; move it to `%s`'s type.";

	string[][] fieldScopes;
	Usage* usage;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse,
		int minAccesses = 5, int ratio = 2, string ignoredTypes = "")
	{

		super(fileName, testCode);
		policy.minAccesses = minAccesses;
		policy.ratio = ratio;
		policy.ignoredTypes = configuredNames(ignoredTypes);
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
		FieldAccess.collectFields(aggregate.members, fields);
		fieldScopes ~= fields;
		auto outerUsage = usage;
		usage = null;
		visitMembers();
		usage = outerUsage;
		fieldScopes = fieldScopes[0 .. $ - 1];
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

		auto parameters = functionType ? functionType.parameterList.parameters : null;

		foreach (parameter; parameters ? (*parameters)[] : null)
		{
			if (parameter.ident !is null)
			{
				methodUsage.variables[parameter.ident.toString().idup] = FieldAccess.typeName(parameter.type);
			}
		}

		usage = &methodUsage;
		super.visit(method);
		usage = null;
		FieldAccess(this).report(method, methodUsage);
	}

	override void visit(AST.VarDeclaration variable)
	{
		if (usage !is null)
		{
			usage.variables[variable.ident.toString().idup] = FieldAccess.typeName(variable.type);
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
			FieldAccess(this).countForeign(owner.ident.toString().idup);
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

	private static struct Usage
	{
		string[string] variables;
		size_t[string] foreign;
		size_t own;
		string[] built;
	}

	private extern (D) static struct AccessPolicy
	{
		size_t minAccesses;
		size_t ratio;
		string[] ignoredTypes;

		/// Ignoring a template such as `Nullable` also ignores its instances, like `Nullable!Cursor`
		bool isIgnored(string type)
		{
			import std.algorithm.searching : findSplitBefore;

			return ignoredTypes.canFind(type.findSplitBefore("!")[0]);
		}
	}

	AccessPolicy policy;

	private extern (D) static struct FieldAccess
	{
		FeatureEnvyCheck analyzer;

		static void collectFields(AST.Dsymbols* symbols, ref string[] fields)
		{
			if (symbols is null)
			{
				return;
			}

			fields.reserve(fields.length + symbols.length);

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

		void countForeign(string name)
		{
			const isOwnField = analyzer.fieldScopes[$ - 1].canFind(name);
			auto type = name in analyzer.usage.variables;

			if (!isOwnField && type !is null && !analyzer.policy.isIgnored(*type))
			{
				analyzer.usage.foreign[name]++;
			}
		}

		void report(AST.FuncDeclaration method, ref Usage methodUsage)
		{
			foreach (name, count; methodUsage.foreign)
			{
				const isEnvious = count >= analyzer.policy.minAccesses
					&& count > methodUsage.own * analyzer.policy.ratio && !methodUsage.built.canFind(name);

				if (isEnvious)
				{
					analyzer.addErrorMessage(analyzer.nameRange(method), KEY,
						MESSAGE.format(method.ident.toString(), name, count, methodUsage.own, name));
				}
			}
		}

		/// The declared type without its qualifiers, or null for an inferred `auto` type
		static string typeName(AST.Type type)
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
