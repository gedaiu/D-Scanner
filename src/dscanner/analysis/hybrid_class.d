module dscanner.analysis.hybrid_class;

import dscanner.analysis.base;
import dmd.astenums : STC;
import std.algorithm : any, find;
import std.range : empty, front;

/// Checks for classes that mix public mutable fields with public methods
extern (C++) class HybridClassCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"hybrid_class_check";

	enum string KEY = "dscanner.style.hybrid_class";
	enum string MESSAGE = "Class `%s` mixes public fields and methods; make the fields private or turn it into a plain struct.";

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.ClassDeclaration classDeclaration)
	{
		import std.format : format;

		const readOnlyStorage = (members.storageClass | classDeclaration.storage_class) & (STC.const_ | STC.immutable_);
		const collected = visitMembers(classDeclaration, readOnlyStorage);

		if (!classDeclaration.isAnonymous() && collected.isHybrid)
		{
			addErrorMessage(nameRange(classDeclaration), KEY, MESSAGE.format(classDeclaration.ident.toString()));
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
		const isClassOrFunction = member && (member.isAggregateDeclaration() || member.isFuncDeclaration());
		return isClassOrFunction ? member : null;
	}

	override void visit(AST.VarDeclaration variable)
	{
		const isPublicField = members.isPublic && isMutableInstanceField(variable, members.storageClass);

		if (isPublicField)
		{
			members.add(Members.field);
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

	override void visit(AST.ConditionalDeclaration conditionalDeclaration)
	{
		const key = conditionKey(conditionalDeclaration.condition);
		auto worldsBefore = members.worlds;
		members.worlds = worldsBefore.assuming(key, true);
		visitDeclarations(conditionalDeclaration.decl);
		auto worldsAfterThen = members.worlds;
		members.worlds = worldsBefore.assuming(key, false);
		visitDeclarations(conditionalDeclaration.elsedecl);
		members.worlds ~= worldsAfterThen;
	}

	extern (D) private void visitDeclarations(AST.Dsymbols* declarations)
	{
		if (declarations)
		{
			foreach (declaration; (*declarations)[])
			{
				declaration.accept(this);
		}
			}
	}

	extern (D) private static string conditionKey(AST.Condition condition)
	{
		if (auto versionCondition = condition.isVersionCondition())
		{
			return "version " ~ versionCondition.ident.toString().idup;
		}

		if (auto debugCondition = condition.isDebugCondition())
		{
			return debugCondition.ident ? "debug " ~ debugCondition.ident.toString().idup : null;
		}

		return null;
	}

	override void visit(AST.VisibilityDeclaration visibilityDeclaration)
	{
		const outerIsPublic = members.isPublic;
		members.isPublic = isPublic(visibilityDeclaration.visibility.kind);
		super.visit(visibilityDeclaration);
		members.isPublic = outerIsPublic;
	}

	override void visit(AST.FuncDeclaration func)
	{
		const isPublicMethod = members.isPublic && !((func.storage_class | members.storageClass) & STC.static_);

		if (isPublicMethod)
		{
			members.add(Members.method);
		}

		visitMembers(func);
	}

	extern (D) private Members visitMembers(Node)(Node node, STC inheritedStorage = STC.init)
	{
		auto outerMembers = members;
		members = Members();
		members.storageClass = inheritedStorage;
		super.visit(node);
		auto collected = members;
		members = outerMembers;
		return collected;
	}

	extern (D) private static bool isPublic(AST.Visibility.Kind kind)
	{
		return kind == AST.Visibility.Kind.public_ || kind == AST.Visibility.Kind.export_;
	}

	extern (D) private static bool isMutableInstanceField(AST.VarDeclaration variable, STC inheritedStorage)
	{
		enum nonFieldStorage = STC.static_ | STC.gshared | STC.const_ | STC.immutable_ | STC.manifest;
		const isQualified = variable.type !is null && (variable.type.isConst() || variable.type.isImmutable());
		return !((variable.storage_class | inheritedStorage) & nonFieldStorage) && !isQualified;
	}

	private Members members;
}

private struct Choice
{
	string condition;
	bool taken;
}

/// One possible build: which member kinds exist in it and which conditions it assumed.
private struct World
{
	ubyte kinds;
	Choice[] choices;
}

private struct Members
{
	bool isPublic = true;
	STC storageClass;
	World[] worlds = [World.init];

	enum ubyte field = 1;
	enum ubyte method = 2;

	void add(ubyte kind)
	{
		worlds = worlds.dup;

		foreach (ref world; worlds)
		{
			world.kinds |= kind;
		}
	}

	bool isHybrid() const
	{
		return worlds.any!(world => world.kinds == (field | method));
	}
}

/// Keeps the builds compatible with `condition` evaluating to `taken`, recording that choice.
private World[] assuming(World[] worlds, string condition, bool taken)
{
	World[] result;

	foreach (world; worlds)
	{
		const previous = world.choices.find!(choice => choice.condition == condition);

		if (condition is null)
		{
			result ~= World(world.kinds, world.choices.dup);
		}
		else if (previous.empty)
		{
			result ~= World(world.kinds, world.choices ~ Choice(condition, taken));
		}
		else if (previous.front.taken == taken)
		{
			result ~= World(world.kinds, world.choices.dup);
		}
	}

	return result;
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	StaticAnalysisConfig sac = disabledConfig();
	sac.hybrid_class_check = Check.enabled;

	assertAnalyzerWarnings(q{
		class Point /+
		      ^^^^^ [warn]: Class `Point` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
		{
			int x;
			void move() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Point
		{
			int x;
			int y;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Mover
		{
			void move() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Counter
		{
			private int count;
			void increment() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Counter
		{
		private:
			int count;
		public:
			void increment() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Counter
		{
			private
			{
				int count;
				int limit;
			}
			void increment() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Counter
		{
			protected int count;
			package int limit;
			package(foo) int step;
			void increment() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Counter
		{
		protected:
			int count;
		package:
			int limit;
		public:
			void increment() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Counter /+
		      ^^^^^^^ [warn]: Class `Counter` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
		{
		private:
			int hidden;
		public:
			int count;
			void increment() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Widget /+
		      ^^^^^^ [warn]: Class `Widget` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
		{
			int width;
			@property int area() { return width; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Box(T) /+
		      ^^^ [warn]: Class `Box` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
		{
			T content;
			void clear() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Outer
		{
			class Inner /+
			      ^^^^^ [warn]: Class `Inner` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
			{
				int x;
				void move() {}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Service /+
		      ^^^^^^^ [warn]: Class `Service` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
		{
			export int port;
			void start() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Point /+
		      ^^^^^ [warn]: Class `Point` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
		{
			int x, y;
			void move() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Limits
		{
			const int low = 1;
			immutable int high = 2;
			const(int) middle = 3;
			immutable(int) top = 4;
			enum int step = 5;
			enum size = 6;
			void check() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Registry
		{
			static int count;
			__gshared int shared_;
			static immutable string name = "registry";
			void register() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Resource
		{
			int handle;
			this(int handle) {}
			~this() {}
			this(this) {}
			invariant { assert(handle >= 0); }
			static this() {}
			static ~this() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Factory
		{
			int created;
			static Factory make() { return null; }
			static void reset() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		struct Point
		{
			int x;
			void move() {}
		}
		union Variant
		{
			int number;
			void reset() {}
		}
		interface Shape
		{
			void draw();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		abstract class Shape
		{
			abstract void draw();
			void render() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Outer
		{
			int x;
			class Inner
			{
				void move() {}
			}
		}
		class Holder
		{
			class Item
			{
				int value;
			}
			void run() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Counter
		{
			int count;
			private void reset() {}
			protected void bump() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Runner
		{
			void run()
			{
				int local;
				local++;
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Shell
		{
			struct Point
			{
				int x;
			}
			void move() {}
		}
		class Wrapper
		{
			union Variant
			{
				int number;
			}
			interface Shape
			{
				void draw();
			}
			void run() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Host
		{
			void run()
			{
				class Local /+
				      ^^^^^ [warn]: Class `Local` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
				{
					int x;
					void move() {}
				}
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Settings
		{
			int volume;
			interface Listener
			{
				void changed();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Registry
		{
		static:
			int count;
			void register() {}
		}
		class Cache
		{
			static
			{
				int hits;
			}
			void clear() {}
		}
		class Limits
		{
		const:
			int low = 1;
			void check() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Factory
		{
			int created;
		static:
			Factory make() { return null; }
		}
		class Builder
		{
			int steps;
			static { void build() {} }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Vector /+
		      ^^^^^^ [warn]: Class `Vector` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
		{
			int x;
			Vector opBinary(string op)(Vector other) { return this; }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Button
		{
			void delegate() onClick = () {};
			int function(int) twice = (int value) => value * 2;
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Built
		{
			this() { int local; }
			void run() {}
		}
		class Tested
		{
			unittest { int local; }
			void run() {}
		}
		class Closed
		{
			~this() { int local; }
			invariant { int local; }
			void run() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		const class Frozen
		{
			int value;
			void f() {}
		}
		immutable class Fixed
		{
			int value;
			void f() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Platform
		{
			version (Windows) { int value; } else { void f() {} }
		}
		class Staged
		{
			static if (true) { int value; } else { void f() {} }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class Platform /+
		      ^^^^^^^^ [warn]: Class `Platform` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
		{
			version (Windows) { int value; }
			void f() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class C
		{
			int n;
			struct Local(T) { void f() {} }
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		class C
		{
			version (Windows) int value;
			version (Windows) {} else void f() {}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
			auto c = new class { int a; void b() {} };
		}
	}c, sac);
}
