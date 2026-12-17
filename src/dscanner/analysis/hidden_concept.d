module dscanner.analysis.hidden_concept;

import dscanner.analysis.base;
import dmd.astenums : STC;
import dmd.dsymbol : DSYM;
import std.algorithm : canFind, filter, map;
import std.array : array, join;
import std.format : format;

/// Points at concepts hidden inside a type: private state, accessors, data clumps and private helpers
extern (C++) class HiddenConceptCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"hidden_concept_check";

	enum string KEY = "dscanner.style.hidden_concept";
	enum string PRIVATE_FIELD_MESSAGE = "Field `%s` is private; make it public, or move it with the code that uses it into its own type.";
	enum string ACCESSOR_MESSAGE = "`%s` only exposes field `%s`; make the field public instead.";
	enum string FIELD_CLUMP_MESSAGE = "Class `%s` has %s public fields next to its methods; move them into a struct.";
	enum string PRIVATE_FUNCTIONS_MESSAGE = "`%s` has %s private functions (%s); extract them into a new type.";

	enum minClumpFields = 3;
	enum minPrivateFunctions = 2;

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.Module moduleDeclaration)
	{
		auto members = collectMembers(moduleDeclaration.members);
		auto moduleName = moduleDeclaration.md ? moduleDeclaration.md.toString().idup : "module";
		reportPrivateFunctions(moduleName, members.functions, null);
		super.visit(moduleDeclaration);
	}

	override void visit(AST.ClassDeclaration classDeclaration)
	{
		if (!classDeclaration.isAnonymous())
			checkAggregate(classDeclaration, true);
		super.visit(classDeclaration);
	}

	override void visit(AST.StructDeclaration structDeclaration)
	{
		if (!structDeclaration.isAnonymous())
			checkAggregate(structDeclaration, false);
		super.visit(structDeclaration);
	}

	override void visit(AST.TemplateDeclaration templateDeclaration)
	{
		const hasSingleMember = templateDeclaration.members && templateDeclaration.members.length == 1;
		auto member = hasSingleMember ? (*templateDeclaration.members)[0] : null;
		if (member && member.isAggregateDeclaration())
			return member.accept(this);
		super.visit(templateDeclaration);
	}

	extern (D) private void checkAggregate(AST.AggregateDeclaration aggregate, bool isClass)
	{
		auto members = collectMembers(aggregate.members);
		auto fieldNames = members.fields.map!(field => field.symbol.ident.toString().idup).array;

		foreach (field; members.fields.filter!(field => field.visibility == Visibility.private_))
			addErrorMessage(nameRange(field.symbol), KEY, PRIVATE_FIELD_MESSAGE.format(field.symbol.ident.toString()));

		foreach (method; members.functions.filter!(method => method.visibility == Visibility.public_))
			reportAccessor(method.symbol.isFuncDeclaration(), fieldNames);

		const aggregateName = aggregate.ident.toString().idup;
		reportPrivateFunctions(aggregateName, members.functions, aggregate);

		const publicFieldCount = members.fields.filter!(field => field.visibility == Visibility.public_ && field.isMutable).array.length;
		const hasMethods = members.functions.canFind!(method => method.visibility == Visibility.public_);
		if (isClass && hasMethods && publicFieldCount >= minClumpFields)
			addErrorMessage(nameRange(aggregate), KEY, FIELD_CLUMP_MESSAGE.format(aggregateName, publicFieldCount));
	}

	/// Reports on `anchor`, or on the first private function when there is no owning type
	extern (D) private void reportPrivateFunctions(string ownerName, Member[] functions, AST.Dsymbol anchor)
	{
		auto privateOnly = functions.filter!(function_ => function_.visibility == Visibility.private_).array;
		if (privateOnly.length < minPrivateFunctions)
			return;

		auto names = privateOnly.map!(function_ => function_.symbol.ident.toString().idup).join(", ");
		auto reported = anchor ? anchor : privateOnly[0].symbol;
		addErrorMessage(nameRange(reported), KEY, PRIVATE_FUNCTIONS_MESSAGE.format(ownerName, privateOnly.length, names));
	}

	extern (D) private void reportAccessor(AST.FuncDeclaration method, string[] fieldNames)
	{
		if (method is null || method.storage_class & (STC.override_ | STC.abstract_))
			return;

		const exposedField = accessedField(method);
		if (exposedField.length && fieldNames.canFind(exposedField))
			addErrorMessage(nameRange(method), KEY, ACCESSOR_MESSAGE.format(method.ident.toString(), exposedField));
	}

	/// The field a getter returns or a setter assigns from its only parameter, or null
	extern (D) private static string accessedField(AST.FuncDeclaration method)
	{
		auto functionType = method.type ? method.type.isTypeFunction() : null;
		auto statement = method.fbody ? onlyStatement(method.fbody) : null;
		if (functionType is null || statement is null)
			return null;

		const parameterCount = functionType.parameterList.length;
		if (auto returnStatement = statement.isReturnStatement())
			return parameterCount == 0 ? fieldName(returnStatement.exp) : null;

		auto expressionStatement = statement.isExpStatement();
		auto assignment = expressionStatement && expressionStatement.exp ? expressionStatement.exp.isAssignExp() : null;
		const assignsParameter = assignment && parameterCount == 1 && assignment.e2.isIdentifierExp();
		return assignsParameter ? fieldName(assignment.e1) : null;
	}

	extern (D) private static AST.Statement onlyStatement(AST.Statement statement)
	{
		if (auto scoped = statement.isScopeStatement())
			return scoped.statement ? onlyStatement(scoped.statement) : null;

		auto compound = statement.isCompoundStatement();
		if (compound is null)
			return statement;

		auto statements = compound.statements[].filter!(nested => nested !is null).array;
		return statements.length == 1 ? onlyStatement(statements[0]) : null;
	}

	extern (D) private static string fieldName(AST.Expression expression)
	{
		if (expression is null)
			return null;
		if (auto identifier = expression.isIdentifierExp())
			return identifier.ident.toString().idup;

		auto member = expression.isDotIdExp();
		const isThisMember = member && member.e1.isThisExp();
		return isThisMember ? member.ident.toString().idup : null;
	}

	extern (D) private Members collectMembers(AST.Dsymbols* symbols)
	{
		Members members;
		collectInto(members, symbols, Visibility.public_, STC.init);
		return members;
	}

	extern (D) private void collectInto(ref Members members, AST.Dsymbols* symbols, Visibility visibility, STC storage)
	{
		if (symbols is null)
			return;

		foreach (symbol; (*symbols)[])
			collectSymbol(members, symbol, visibility, storage);
	}

	extern (D) private void collectSymbol(ref Members members, AST.Dsymbol symbol, Visibility visibility, STC storage)
	{
		if (auto visibilityDeclaration = symbol.isVisibilityDeclaration())
			return collectInto(members, visibilityDeclaration.decl, visibilityOf(visibilityDeclaration.visibility.kind), storage);

		if (auto storageDeclaration = symbol.isStorageClassDeclaration())
			return collectInto(members, storageDeclaration.decl, visibility, storage | storageDeclaration.stc);

		if (symbol.dsym == DSYM.conditionalDeclaration || symbol.isStaticIfDeclaration())
			return collectConditional(members, cast(AST.ConditionalDeclaration) cast(void*) symbol, visibility, storage);

		if (auto attribute = symbol.isAttribDeclaration())
			return collectInto(members, attribute.decl, visibility, storage);

		if (auto variable = symbol.isVarDeclaration())
			return collectField(members, variable, visibility, storage);

		if (auto function_ = symbol.isFuncDeclaration())
			return collectFunction(members, function_, visibility);

		auto templateDeclaration = symbol.isTemplateDeclaration();
		auto templated = templateDeclaration ? templateDeclaration.onemember : null;
		if (templated is null && templateDeclaration && templateDeclaration.members && templateDeclaration.members.length == 1)
			templated = (*templateDeclaration.members)[0];
		if (templated && templated.isFuncDeclaration())
			members.functions ~= Member(templateDeclaration, visibility);
	}

	extern (D) private void collectConditional(ref Members members, AST.ConditionalDeclaration conditional, Visibility visibility, STC storage)
	{
		auto versionCondition = conditional.condition ? conditional.condition.isVersionCondition() : null;
		const isTestOnly = versionCondition && versionCondition.ident && versionCondition.ident.toString() == "unittest";
		if (!isTestOnly)
			collectInto(members, conditional.decl, visibility, storage);
		collectInto(members, conditional.elsedecl, visibility, storage);
	}

	extern (D) private static void collectField(ref Members members, AST.VarDeclaration variable, Visibility visibility, STC storage)
	{
		enum nonFieldStorage = STC.static_ | STC.gshared | STC.manifest;
		const allStorage = variable.storage_class | storage;
		if (allStorage & nonFieldStorage)
			return;

		const isQualified = variable.type !is null && (variable.type.isConst() || variable.type.isImmutable());
		const isMutable = !(allStorage & (STC.const_ | STC.immutable_)) && !isQualified;
		members.fields ~= Member(variable, visibility, isMutable);
	}

	extern (D) private static void collectFunction(ref Members members, AST.FuncDeclaration function_, Visibility visibility)
	{
		const isSpecial = function_.ident is null || function_.ident.toString().length > 1 && function_.ident.toString()[0 .. 2] == "__";
		if (!isSpecial)
			members.functions ~= Member(function_, visibility);
	}

	extern (D) private static Visibility visibilityOf(AST.Visibility.Kind kind)
	{
		switch (kind)
		{
		case AST.Visibility.Kind.private_:
			return Visibility.private_;
		case AST.Visibility.Kind.public_:
		case AST.Visibility.Kind.export_:
			return Visibility.public_;
		default:
			return Visibility.restricted;
		}
	}

	private static struct Member
	{
		AST.Dsymbol symbol;
		Visibility visibility;
		bool isMutable;
	}

	private static struct Members
	{
		Member[] fields;
		Member[] functions;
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
			            ^^^^^ [warn]: Field `count` is private; make it public, or move it with the code that uses it into its own type. +/
		private:
			int limit; /+
			    ^^^^^ [warn]: Field `limit` is private; make it public, or move it with the code that uses it into its own type. +/
		}
	}c, sac);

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

	stderr.writeln("Unittest for HiddenConceptCheck passed.");
}
