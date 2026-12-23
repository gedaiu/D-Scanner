module dscanner.analysis.hidden_concept;

import dscanner.analysis.base;
import dmd.astenums : STC;
import dmd.dsymbol : DSYM;
import std.algorithm : canFind, map;
import std.array : join;
import std.format : format;

/// Points at concepts hidden inside a type: private state, accessors, data clumps and private helpers
extern (C++) final class HiddenConceptCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"hidden_concept_check";

	enum string KEY = "dscanner.style.hidden_concept";
	enum string PRIVATE_FIELD_MESSAGE = "Field `%s` is private; make it public, or move it with the code "
		~ "that uses it into its own type.";
	enum string ACCESSOR_MESSAGE = "`%s` only exposes field `%s`; make the field public instead.";
	enum string FIELD_CLUMP_MESSAGE = "Class `%s` has %s public fields next to its methods; move them into a struct.";
	enum string PRIVATE_FUNCTIONS_MESSAGE = "`%s` has %s private functions (%s); extract them into a new type.";

	enum minClumpFields = 3;
	enum minPrivateFunctions = 2;
	extern (D) static immutable serializationHooks = ["toJson", "fromJson", "toBson", "fromBson", "fromString",
		"toRepresentation", "fromRepresentation"];

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.Module moduleDeclaration)
	{
		auto members = collector.collectMembers(moduleDeclaration.members);
		auto moduleName = moduleDeclaration.md ? moduleDeclaration.md.toString().idup : "module";
		AggregateDiagnostics(this).reportPrivateFunctions(moduleName, members.functions, null);
		super.visit(moduleDeclaration);
	}

	override void visit(AST.ClassDeclaration classDeclaration)
	{
		if (!classDeclaration.isAnonymous())
		{
			AggregateDiagnostics(this).checkAggregate(classDeclaration);
		}

		super.visit(classDeclaration);
	}

	override void visit(AST.StructDeclaration structDeclaration)
	{
		if (!structDeclaration.isAnonymous())
		{
			AggregateDiagnostics(this).checkAggregate(structDeclaration);
		}

		super.visit(structDeclaration);
	}

	override void visit(AST.TemplateDeclaration templateDeclaration)
	{
		const hasSingleMember = templateDeclaration.members && templateDeclaration.members.length == 1;
		auto member = hasSingleMember ? (*templateDeclaration.members)[0] : null;

		if (member && member.isAggregateDeclaration())
		{
			return member.accept(this);
		}

		super.visit(templateDeclaration);
	}

	private struct MemberAttributes
	{
		Visibility visibility;
		STC storage;
	}

	private static struct Member
	{
		AST.Dsymbol symbol;
		Visibility visibility;
		bool isMutableData;
		bool isAnnotated;
	}

	private static struct Members
	{
		Member[] fields;
		Member[] functions;
	}

	private extern (D) static struct MemberCollector
	{
		size_t annotationDepth;

		Members collectMembers(AST.Dsymbols* symbols)
		{
			Members members;
			collectInto(members, symbols, MemberAttributes(Visibility.public_, STC.init));
			return members;
		}

		void collectInto(ref Members members, AST.Dsymbols* symbols, MemberAttributes attributes)
		{
			if (symbols is null)
			{
				return;
			}

			foreach (symbol; (*symbols)[])
			{
				collectSymbol(members, symbol, attributes);
			}
		}

		void collectSymbol(ref Members members, AST.Dsymbol symbol, MemberAttributes attributes)
		{
			if (auto attribute = symbol.isAttribDeclaration())
			{
				return collectAttribute(members, attribute, attributes);
			}

			if (auto variable = symbol.isVarDeclaration())
			{
				return collectField(members, variable, attributes);
			}

			if (auto function_ = symbol.isFuncDeclaration())
			{
				return collectFunction(members, function_, attributes.visibility, annotationDepth);
			}

			auto templateDeclaration = symbol.isTemplateDeclaration();
			auto templated = templateDeclaration ? templateDeclaration.onemember : null;

			const hasSingleMember = templateDeclaration && templateDeclaration.members
				&& templateDeclaration.members.length == 1;

			if (templated is null && hasSingleMember)
			{
				templated = (*templateDeclaration.members)[0];
			}

			if (templated && templated.isFuncDeclaration())
			{
				members.functions ~= Member(templateDeclaration, attributes.visibility);
			}
		}

		void collectAttribute(ref Members members, AST.AttribDeclaration attribute, MemberAttributes attributes)
		{
			if (auto visibilityDeclaration = attribute.isVisibilityDeclaration())
			{
				return collectInto(members, visibilityDeclaration.decl,
					MemberAttributes(visibilityOf(visibilityDeclaration.visibility.kind), attributes.storage));
			}

			if (auto storageDeclaration = attribute.isStorageClassDeclaration())
			{
				return collectInto(members, storageDeclaration.decl,
					MemberAttributes(attributes.visibility, attributes.storage | storageDeclaration.stc));
			}

			const kind = attribute.dsym;
			auto declarations = attribute.decl;

			if (kind == DSYM.userAttributeDeclaration)
			{
				annotationDepth++;
				scope (exit)
					annotationDepth--;
				return collectInto(members, declarations, attributes);
			}

			if (kind == DSYM.conditionalDeclaration || kind == DSYM.staticIfDeclaration)
			{
				return collectConditional(members, cast(AST.ConditionalDeclaration) cast(void*) attribute, attributes);
			}

			collectInto(members, declarations, attributes);
		}

		void collectConditional(ref Members members, AST.ConditionalDeclaration conditional,
			MemberAttributes attributes)
		{
			const isTestOnly = isUnittestCondition(conditional);

			if (!isTestOnly)
			{
				collectInto(members, conditional.decl, attributes);
			}

			collectInto(members, conditional.elsedecl, attributes);
		}

		static void collectField(ref Members members, AST.VarDeclaration variable, MemberAttributes attributes)
		{
			enum nonFieldStorage = STC.static_ | STC.gshared | STC.manifest;
			const allStorage = variable.storage_class | attributes.storage;

			if (allStorage & nonFieldStorage)
			{
				return;
			}

			auto fieldType = variable.type;
			const isQualified = fieldType !is null && (fieldType.isConst() || fieldType.isImmutable());
			const isMutable = !(allStorage & (STC.const_ | STC.immutable_)) && !isQualified;
			members.fields ~= Member(variable, attributes.visibility, isMutable && isPlainData(fieldType));
		}

		static void collectFunction(ref Members members, AST.FuncDeclaration function_,
			Visibility visibility, size_t annotationDepth)
		{
			import std.algorithm : startsWith;

			const isSpecial = function_.ident is null || function_.ident.toString().startsWith("__");

			if (!isSpecial)
			{
				members.functions ~= Member(function_, visibility, isAnnotated: annotationDepth > 0);
			}
		}

		/// Basic types, strings, and arrays or maps of them: the values a struct would hold, unlike collaborators
		static bool isPlainData(AST.Type type)
		{
			if (type is null)
			{
				return false;
			}

			if (type.isTypeBasic())
			{
				return true;
			}

			if (auto identifier = type.isTypeIdentifier())
			{
				return ["string", "wstring", "dstring", "size_t", "ptrdiff_t"].canFind(identifier.ident.toString());
			}

			return isPlainArray(type);
		}

		static bool isPlainArray(AST.Type type)
		{
			if (auto map = type.isTypeAArray())
			{
				return isPlainData(map.next) && isPlainData(map.index);
			}

			if (auto dynamicArray = type.isTypeDArray())
			{
				return isPlainData(dynamicArray.next);
			}

			auto staticArray = type.isTypeSArray();
			return staticArray && isPlainData(staticArray.next);
		}

		static Visibility visibilityOf(AST.Visibility.Kind kind)
		{
			alias Kind = AST.Visibility.Kind;

			switch (kind)
			{
			case Kind.private_:
				return Visibility.private_;
			case Kind.public_:
			case Kind.export_:
				return Visibility.public_;
			default:
				return Visibility.restricted;
			}
		}
	}

	MemberCollector collector;

	private extern (D) static struct FieldAccessor
	{
		static string[] inheritedFields(Member[] functions)
		{
			import std.array : appender;

			auto fields = appender!(string[])();

			foreach (member; functions)
			{
				auto method = member.symbol.isFuncDeclaration();

				if (member.visibility == Visibility.public_ && method !is null)
				{
					fields.put(accessedField(method));
				}
			}

			return fields.data;
		}

		/// The field a getter returns or a setter assigns from its only parameter, or null
		static string accessedField(AST.FuncDeclaration method)
		{
			auto functionType = method.type ? method.type.isTypeFunction() : null;
			auto statement = method.fbody ? onlyStatement(method.fbody) : null;

			if (functionType is null || statement is null)
			{
				return null;
			}

			const parameterCount = functionType.parameterList.length;

			if (auto returnStatement = statement.isReturnStatement())
			{
				return parameterCount == 0 ? fieldName(returnStatement.exp) : null;
			}

			auto expressionStatement = statement.isExpStatement();
			auto assignment = expressionStatement && expressionStatement.exp
				? expressionStatement.exp.isAssignExp() : null;
			const assignsParameter = assignment && parameterCount == 1 && assignment.e2.isIdentifierExp();
			return assignsParameter ? fieldName(assignment.e1) : null;
		}

		static AST.Statement onlyStatement(AST.Statement statement)
		{
			if (auto scoped = statement.isScopeStatement())
			{
				return scoped.statement ? onlyStatement(scoped.statement) : null;
			}

			auto compound = statement.isCompoundStatement();

			if (compound is null)
			{
				return statement;
			}

			AST.Statement child;

			foreach (nested; compound.statements[])
			{
				if (nested is null)
				{
					continue;
				}

				if (child !is null)
				{
					return null;
				}

				child = nested;
			}

			return child ? onlyStatement(child) : null;
		}

		static string fieldName(AST.Expression expression)
		{
			if (expression is null)
			{
				return null;
			}

			if (auto identifier = expression.isIdentifierExp())
			{
				return identifier.ident.toString().idup;
			}

			auto member = expression.isDotIdExp();
			const isThisMember = member && member.e1.isThisExp();
			return isThisMember ? member.ident.toString().idup : null;
		}
	}

	private extern (D) static struct AggregateDiagnostics
	{
		HiddenConceptCheck analyzer;

		/// Excludes inherited accessor contracts, serialization hooks and methods called through reflection.
		void checkAggregate(AST.AggregateDeclaration aggregate)
		{
			auto members = analyzer.collector.collectMembers(aggregate.members);
			bool isSelfSerialized;
			bool hasMethods;

			foreach (member; members.functions)
			{
				isSelfSerialized |= serializationHooks.canFind(member.symbol.ident.toString());
				hasMethods |= member.visibility == Visibility.public_;
			}

			auto classDeclaration = aggregate.isClassDeclaration();
			const hasBaseTypes = classDeclaration && classDeclaration.baseclasses
				&& classDeclaration.baseclasses.length > 0;
			auto contractFields = hasBaseTypes ? FieldAccessor.inheritedFields(members.functions) : null;
			auto fieldNames = new string[members.fields.length];
			size_t publicFieldCount;

			foreach (index, field; members.fields)
			{
				const name = field.symbol.ident.toString().idup;
				fieldNames[index] = name;

				if (contractFields.canFind(name))
				{
					continue;
				}

				publicFieldCount += field.visibility == Visibility.public_ && field.isMutableData;

				if (!isSelfSerialized && field.visibility == Visibility.private_)
				{
					analyzer.addErrorMessage(analyzer.nameRange(field.symbol), KEY, PRIVATE_FIELD_MESSAGE.format(name));
				}
			}

			foreach (method; hasBaseTypes || isSelfSerialized ? null : members.functions)
			{
				if (method.visibility == Visibility.public_ && !method.isAnnotated)
				{
					reportAccessor(method.symbol.isFuncDeclaration(), fieldNames);
				}
			}

			const aggregateName = aggregate.ident.toString().idup;
			reportPrivateFunctions(aggregateName, members.functions, aggregate);

			if (classDeclaration && hasMethods && publicFieldCount >= minClumpFields)
			{
				analyzer.addErrorMessage(analyzer.nameRange(aggregate), KEY,
					FIELD_CLUMP_MESSAGE.format(aggregateName, publicFieldCount));
			}
		}

		/// Reports on `anchor`, or on the first function when there is no owning type
		private void reportPrivateFunctions(string ownerName, Member[] functions, AST.Dsymbol anchor)
		{
			import std.array : appender;

			auto privateNames = appender!(string[])();
			auto reported = anchor;

			foreach (member; functions)
			{
				const name = member.symbol.ident.toString().idup;

				if (member.visibility != Visibility.private_ || privateNames.data.canFind(name))
				{
					continue;
				}

				privateNames.put(name);
				reported = reported ? reported : member.symbol;
			}

			auto names = privateNames.data;

			if (names.length < minPrivateFunctions)
			{
				return;
			}

			analyzer.addErrorMessage(analyzer.nameRange(reported), KEY,
				PRIVATE_FUNCTIONS_MESSAGE.format(ownerName, names.length, names.join(", ")));
		}

		void reportAccessor(AST.FuncDeclaration method, string[] fieldNames)
		{
			if (method is null || method.storage_class & (STC.override_ | STC.abstract_))
			{
				return;
			}

			const exposedField = FieldAccessor.accessedField(method);

			if (exposedField.length && fieldNames.canFind(exposedField))
			{
				analyzer.addErrorMessage(analyzer.nameRange(method), KEY,
					ACCESSOR_MESSAGE.format(method.ident.toString(), exposedField));
			}
		}
	}
}

private enum Visibility
{
	public_,
	private_,
	restricted,
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
	import std.stdio : stderr;
	import dmd.astcodegen : ASTCodegen;

	StaticAnalysisConfig sac = disabledConfig();
	sac.hidden_concept_check = Check.enabled;

	assertAnalyzerWarnings(q{
		class Point
		{
			int x;
			int y;
			void move() {}
		}
		struct Size
		{
			int width;
			int height;
			int depth;
			int area() { return width * height; }
		}
		class Holder
		{
			private void reset() {}
			protected int count;
			package int limit;
			static private int instances;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Counter
		{
			private int count; /+
			            ^^^^^ [warn]: %s +/
		private:
			int limit; /+
			    ^^^^^ [warn]: %s +/
		}
	}c.format(
		HiddenConceptCheck!ASTCodegen.PRIVATE_FIELD_MESSAGE.format("count"),
		HiddenConceptCheck!ASTCodegen.PRIVATE_FIELD_MESSAGE.format("limit"),
	), sac);

	assertAnalyzerWarnings(q{
		class Counter
		{
			int count;
			int value() { return count; } /+
			    ^^^^^ [warn]: `value` only exposes field `count`; make the field public instead. +/
			void value(int newValue) { this.count = newValue; } /+
			     ^^^^^ [warn]: `value` only exposes field `count`; make the field public instead. +/
			int doubled() { return count * 2; }
			void reset() { count = 0; }
			override string toString() { return name; }
			string name;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Request /+
		      ^^^^^^^ [warn]: Class `Request` has 3 public fields next to its methods; move them into a struct. +/
		{
			string path;
			string method;
			int status;
			const string protocol = "http";
			void send() {}
		}
		class Config
		{
			string path;
			string method;
			int status;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Parser /+
		      ^^^^^^ [warn]: `Parser` has 2 private functions (skipSpaces, readWord); extract them into a new type. +/
		{
			void parse() {}
			private void skipSpaces() {}
			private string readWord()() { return null; }
		}
		class Single
		{
			void run() {}
			private void helper() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		module tools;

		void run() {}
		private void first() {} /+
		             ^^^^^ [warn]: `tools` has 2 private functions (first, second); extract them into a new type. +/
		private void second() {}
		version (unittest)
		{
			private void fixture() {}
			private void otherFixture() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Operation : IOperation
		{
			private int _rule;
			int rule() { return _rule; }
		}
		class Query : IQuery
		{
			IQuery parent;
			IQuery and() { return parent; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Geometry
		{
			void normalize() {}
			private void fix(int value) {}
			private void fix(string value) {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Service
		{
			Crate crate;
			Cache cache;
			Logger logger;
			void run() {}
		}
		class Limits /+
		      ^^^^^^ [warn]: Class `Limits` has 3 public fields next to its methods; move them into a struct. +/
		{
			string[] hosts;
			int[string] counts;
			bool enabled;
			Crate crate;
			void check() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct LazyTime
		{
			private string raw;
			private long cached;
			Json toJson() const { return Json(raw); }
			long toType() const { return cached; }
		}
		class StoredFile
		{
			private string path;
			override string toString() const { return path; }
			static StoredFile fromString(string path) { return null; }
		}
		class Middleware
		{
			Parameters params;
			@any void any(Parameters params) { this.params = params; }
			@replace @safe string current() { return params.value; }
			string name;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Cache
		{
			private string raw; /+
			               ^^^ [warn]: %s +/
			string value() const { return raw; } /+
			       ^^^^^ [warn]: `value` only exposes field `raw`; make the field public instead. +/
		}
		class Model
		{
			string name;
			@safe string getName() { return name; } /+
			             ^^^^^^^ [warn]: `getName` only exposes field `name`; make the field public instead. +/
		}
	}c.format(
		HiddenConceptCheck!ASTCodegen.PRIVATE_FIELD_MESSAGE.format("raw"),
	), sac);

	stderr.writeln("Unittest for HiddenConceptCheck passed.");
}
