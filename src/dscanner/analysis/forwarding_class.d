module dscanner.analysis.forwarding_class;

import dscanner.analysis.base;
import dmd.astenums : STC;
import dmd.visitor : SemanticTimeTransitiveVisitor;
import std.algorithm.searching : canFind;

/// Checks for classes whose methods all forward to a single field
extern (C++) class ForwardingClassCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"forwarding_class_check";

	enum string KEY = "dscanner.style.forwarding_class";
	enum string MESSAGE = "Class `%s` only forwards calls to `%s`; use the field directly or alias this.";

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.ClassDeclaration classDeclaration)
	{
		import std.algorithm.searching : canFind;
		import std.format : format;

		const collected = visitMembers(classDeclaration);

		if (!classDeclaration.isAnonymous() && collected.methodCount >= 2 && collected.allForward && collected.fieldNames.canFind(collected.target))
		{
			addErrorMessage(nameRange(classDeclaration), KEY,
				MESSAGE.format(classDeclaration.ident.toString(), collected.target));
		}
	}

	override void visit(AST.StructDeclaration structDeclaration)
	{
		visitMembers(structDeclaration);
	}

	override void visit(AST.UnionDeclaration unionDeclaration)
	{
		visitMembers(unionDeclaration);
	}

	override void visit(AST.InterfaceDeclaration interfaceDeclaration)
	{
		visitMembers(interfaceDeclaration);
	}

	override void visit(AST.StorageClassDeclaration storageClassDeclaration)
	{
		const outerStorageClass = members.storageClass;
		members.storageClass |= storageClassDeclaration.stc;
		super.visit(storageClassDeclaration);
		members.storageClass = outerStorageClass;
	}

	override void visit(AST.TemplateDeclaration templateDeclaration)
	{
		auto member = eponymousClassOrFunction(templateDeclaration);

		if (member is null)
		{
			return super.visit(templateDeclaration);
		}

		member.accept(this);
	}

	extern (D) private static AST.Dsymbol eponymousClassOrFunction(AST.TemplateDeclaration templateDeclaration)
	{
		const hasSingleMember = templateDeclaration.members && templateDeclaration.members.length == 1;
		auto member = hasSingleMember ? (*templateDeclaration.members)[0] : null;
		const isClassOrFunction = member && (member.isClassDeclaration() || member.isFuncDeclaration());
		return isClassOrFunction ? member : null;
	}

	override void visit(AST.VarDeclaration variable)
	{
		enum nonFieldStorage = STC.static_ | STC.gshared | STC.manifest;

		if (!((variable.storage_class | members.storageClass) & nonFieldStorage))
		{
			members.fieldNames ~= variable.ident.toString();
		}

		super.visit(variable);
	}

	override void visitFuncBody(AST.FuncDeclaration func)
	{
		auto outerMembers = members;
		members = Members();
		super.visitFuncBody(func);
		members = outerMembers;
	}

	override void visit(AST.FuncDeclaration func)
	{
		const isStatic = (func.storage_class | members.storageClass) & STC.static_;

		if (!isStatic)
		{
			members.addMethod(forwardTarget(func));
		}

		visitMembers(func);
	}

	extern (D) private Members visitMembers(Node)(Node node)
	{
		auto outerMembers = members;
		members = Members();
		super.visit(node);
		auto collected = members;
		members = outerMembers;
		return collected;
	}

	extern (D) private static const(char)[] forwardTarget(AST.FuncDeclaration func)
	{
		auto body_ = func.fbody ? func.fbody.isCompoundStatement() : null;
		const isBlockWithOneStatement = body_ !is null && body_.statements.length == 1;
		auto statement = isBlockWithOneStatement ? body_.statements.opIndex(0) : body_ is null ? func.fbody : null;
		auto expression = statement ? statementExpression(statement) : null;
		auto call = expression ? expression.isCallExp() : null;
		auto accessed = call ? call.e1 : expression;
		auto member = accessed ? accessed.isDotIdExp() : null;
		auto templatedMember = accessed ? accessed.isDotTemplateInstanceExp() : null;
		auto receiver = member ? member.e1 : templatedMember ? templatedMember.e1 : null;
		const target = receiver ? fieldName(receiver) : null;
		const isShadowed = receiver && !isThisQualified(receiver) && parameterNames(func).canFind(target);
		const isForwarding = target !is null && !isShadowed
			&& !(call && hasSideEffect(call.arguments));
		return isForwarding ? target : null;
	}

	extern (D) private static string[] parameterNames(AST.FuncDeclaration func)
	{
		auto type = func.type ? func.type.isTypeFunction() : null;
		auto parameters = type ? type.parameterList.parameters : null;
		string[] names;

		foreach (parameter; parameters ? (*parameters)[] : null)
		{
			if (parameter.ident)
			{
				names ~= parameter.ident.toString().idup;
		}
			}

		return names;
	}

	extern (D) private static bool hasSideEffect(AST.Expressions* arguments)
	{
		auto finder = new SideEffectFinder!AST;

		foreach (argument; arguments ? (*arguments)[] : null)
		{
			argument.accept(finder);
		}

		return finder.found;
	}

	extern (D) private static const(char)[] fieldName(AST.Expression expression)
	{
		auto identifier = expression.isIdentifierExp();
		auto access = expression.isDotIdExp();
		const isThisAccess = access && access.e1.isThisExp() !is null;
		return identifier ? identifier.ident.toString()
			: isThisAccess ? access.ident.toString()
			: access ? fieldName(access.e1)
			: null;
	}

	extern (D) private static bool isThisQualified(AST.Expression expression)
	{
		auto access = expression.isDotIdExp();
		return access && (access.e1.isThisExp() !is null || isThisQualified(access.e1));
	}

	extern (D) private static AST.Expression statementExpression(AST.Statement statement)
	{
		auto returned = statement.isReturnStatement();
		auto expressionStatement = statement.isExpStatement();
		return returned ? returned.exp : expressionStatement ? expressionStatement.exp : null;
	}

	private Members members;
}

extern (C++) private class SideEffectFinder(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	bool found;

	override void visit(AST.AssignExp) { found = true; }

	override void visit(AST.BinAssignExp) { found = true; }

	override void visit(AST.PreExp) { found = true; }

	override void visit(AST.PostExp) { found = true; }

	override void visit(AST.CallExp) { found = true; }
}

private struct Members
{
	void addMethod(const(char)[] forwardTarget)
	{
		const isFirstMethod = methodCount == 0;
		allForward = allForward && forwardTarget !is null && (isFirstMethod || forwardTarget == target);
		target = forwardTarget;
		methodCount++;
	}

	STC storageClass;
	const(char)[][] fieldNames;
	size_t methodCount;
	bool allForward = true;
	const(char)[] target;
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.forwarding_class_check = Check.enabled;

	assertAnalyzerWarnings(q{
		class Wrapper /+
		      ^^^^^^^ [warn]: Class `Wrapper` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			int first() { return inner.x(); }
			int second() { return inner.y(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Wrapper
		{
			Inner inner;
			int first() { return inner.x(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Notifier /+
		      ^^^^^^^^ [warn]: Class `Notifier` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			void first(int a) { inner.x(a); }
			void second() { inner.y(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Wrapper /+
		      ^^^^^^^ [warn]: Class `Wrapper` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			int first() { return this.inner.x(); }
			int second() { return inner.y(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Wrapper /+
		      ^^^^^^^ [warn]: Class `Wrapper` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			@property size_t length() { return inner.length; }
			@property size_t capacity() { return inner.capacity; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Wrapper /+
		      ^^^^^^^ [warn]: Class `Wrapper` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			this(Inner inner) { this.inner = inner; }
			~this() { cleanup(); }
			this(this) { copy(); }
			invariant { assert(inner !is null); }
			int first() { return inner.x(); }
			int second() { return inner.y(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Wrapper /+
		      ^^^^^^^ [warn]: Class `Wrapper` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			static Wrapper make() { return new Wrapper; }
			static this() {}
			static ~this() {}
			int first() { return inner.x(); }
			int second() { return inner.y(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Wrapper /+
		      ^^^^^^^ [warn]: Class `Wrapper` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			int first() { return inner.x(); }
			int second() { return inner.y(); }
			static { void build() {} }
		}
		class Labelled /+
		      ^^^^^^^^ [warn]: Class `Labelled` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			int first() { return inner.x(); }
			int second() { return inner.y(); }
		static:
			void build() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Relay
		{
			int first(Inner other) { return other.x(); }
			int second(Inner other) { return other.y(); }
		}
		Inner global;
		class Global
		{
			int first() { return global.x(); }
			int second() { return global.y(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Wrapper /+
		      ^^^^^^^ [warn]: Class `Wrapper` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			struct Point { int x; int norm() { return x * x; } }
			union Variant { int number; void reset() {} }
			interface Shape { void draw(); }
			int first() { return inner.x(); }
			int second() { return inner.y(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Host
		{
			void run()
			{
				class Local /+
				      ^^^^^ [warn]: Class `Local` only forwards calls to `inner`; use the field directly or alias this. +/
				{
					Inner inner;
					int first() { return inner.x(); }
					int second() { return inner.y(); }
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Wrapper(T) /+
		      ^^^^^^^ [warn]: Class `Wrapper` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			T inner;
			int first() { return inner.x(); }
			int second() { return inner.y(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Wrapper
		{
			Inner inner;
			Other other;
			int first() { return inner.x(); }
			int second() { return other.y(); }
		}
		class Doubled
		{
			Inner inner;
			Other other;
			int first() { return inner.x(); }
			int second() { return other.y(); }
			int third() { return inner.z(); }
		}
		class Adder
		{
			Inner inner;
			int first() { return inner.x(); }
			int second() { return inner.y() + 1; }
		}
		class Doer
		{
			Inner inner;
			int first() { return inner.x(); }
			int second() { prepare(); return inner.y(); }
		}
		class Caller
		{
			Inner inner;
			int first() { return inner.x(); }
			int second() { return compute(inner); }
		}
		class Invoker
		{
			Inner inner;
			int first() { return inner(1); }
			int second() { return inner(2); }
		}
		class Chained
		{
			Inner inner;
			int first() { return inner.x().y(); }
			int second() { return inner.x().z(); }
		}
		class Assigner
		{
			Inner inner;
			void first() { inner.x = 1; }
			void second() { inner.y = 2; }
		}
		class Silent
		{
			Inner inner;
			void first() {}
			void second() {}
		}
		class Logger
		{
			Inner inner;
			int first() { return inner.x(); }
			int second() { log(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		abstract class Shape
		{
			Inner inner;
			abstract void draw();
			abstract void erase();
		}
		interface Drawable
		{
			void draw();
			void erase();
		}
		class Half
		{
			Inner inner;
			abstract void draw();
			void erase() { inner.erase(); }
		}
		struct Wrapper
		{
			Inner inner;
			int first() { return inner.x(); }
			int second() { return inner.y(); }
		}
		class Aliased
		{
			Inner inner;
			alias inner this;
		}
		class Single
		{
			Inner inner;
			int first() { return inner.x(); }
		}
		class StaticOnly
		{
			Inner inner;
			static int first() { return inner.x(); }
			static int second() { return inner.y(); }
		}
		class Constructed
		{
			Inner inner;
			this(Inner inner) { this.inner = inner; }
			~this() { inner.close(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Mixed /+
		      ^^^^^ [warn]: Class `Mixed` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			int first() { return inner.x(); }
			void second(int a) { inner.y(a); }
		}
		class Deep /+
		      ^^^^ [warn]: Class `Deep` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			int first() { return inner.a.x(); }
			int second() { return this.inner.b.c.y(); }
		}
		class Renamer /+
		      ^^^^^^^ [warn]: Class `Renamer` only forwards calls to `engine`; use the field directly or alias this. +/
		{
			Engine engine;
			void start() { engine.run(); }
			void stop() { engine.halt(); }
		}
		class Hidden /+
		      ^^^^^^ [warn]: Class `Hidden` only forwards calls to `inner`; use the field directly or alias this. +/
		{
		private:
			Inner inner;
		protected void first() { inner.x(); }
		package int second() { return inner.y(); }
		private int third() { return inner.z(); }
		}
		class Outer
		{
			Inner inner;
			int first() { return inner.x() + 1; }
			class Nested /+
			      ^^^^^^ [warn]: Class `Nested` only forwards calls to `shared_`; use the field directly or alias this. +/
			{
				Inner shared_;
				int first() { return shared_.x(); }
				int second() { return shared_.y(); }
			}
		}
		class Forwarder /+
		      ^^^^^^^^^ [warn]: Class `Forwarder` only forwards calls to `inner`; use the field directly or alias this. +/
		{
			Inner inner;
			class Busy
			{
				Inner other;
				int first() { return other.x() + 1; }
				int second() { return other.y(); }
			}
			int first() { return inner.x(); }
			int second() { return inner.y(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Tripled
		{
			Inner inner;
			int first() { return inner.x(); }
			int second() { return inner.y(); }
			int third() { return inner.z() * 2; }
		}
	}c, sac);
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.forwarding_class_check = Check.enabled;

	assertAnalyzerWarnings(q{
		class C
		{
			int[] items;
			size_t a(int[] items) { return items.length; }
			size_t b(int[] items) { return items.length; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Sink { void send(int n) {} }
		class C
		{
			Sink s;
			int seq;
			void next() { s.send(++seq); }
			void reset() { s.send(seq = 0); }
		}
		class Counting
		{
			Sink s;
			int seq;
			void next() { s.send(seq++); }
			void add() { s.send(seq += 2); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class C /+
		      ^ [warn]: Class `C` only forwards calls to `x`; use the field directly or alias this. +/
		{
			int[] x;
			size_t a() => x.length;
			size_t b() => x.length;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class C /+
		      ^ [warn]: Class `C` only forwards calls to `s`; use the field directly or alias this. +/
		{
			S s;
			void a() { s.run!int(); }
			void b() { s.run!uint(); }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class C /+
		      ^ [warn]: Class `C` only forwards calls to `x`; use the field directly or alias this. +/
		{
			int[] x;
			size_t a(int x) { return this.x.length; }
			size_t b() { return x.length; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int[] items;
		class C
		{
			this() { int[] items; }
			size_t a() => items.length;
			size_t b() => items.length;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		int seq;
		int next() { return ++seq; }
		struct Sink { void send(int n) {} }
		class C { Sink s; void a() { s.send(next()); } void b() { s.send(next()); } }
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
			auto w = new class
			{
				int[] x;
				size_t a() { return x.length; }
				size_t b() { return x.length; }
			};
		}
	}c, sac);
}

unittest
{
	import dmd.astcodegen : ASTCodegen;
	import dscanner.analysis.rundmd : parseDmdModule;
	import std.file : remove, write;

	static size_t warningCount(string code, bool skipTests)
	{
		enum fileName = "forwarding_class_skip_tests.d";
		write(fileName, code);
		scope (exit)
			remove(fileName);
		auto check = new ForwardingClassCheck!ASTCodegen(fileName, skipTests);
		parseDmdModule(fileName, code).accept(check);
		return check.messages.length;
	}

	enum code = "unittest { class C { int[] x; size_t a() { return x.length; } size_t b() { return x.length; } } }";
	assert(warningCount(code, true) == 0);
	assert(warningCount(code, false) == 1);
}
