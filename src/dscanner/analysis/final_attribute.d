//          Copyright Basile Burg 2017.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.final_attribute;

import dscanner.analysis.base;
import dmd.astcodegen;
import dmd.dsymbol;
import dmd.tokens : TOK;
import std.string : format;

/// Flags `final` where the declaration cannot be overridden.
extern (C++) final class FinalAttributeChecker(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"final_attribute_check";

	enum Parent
	{
		module_,
		struct_,
		union_,
		class_,
		function_,
		interface_
	}

	extern(D) this(string fileName)
	{
		super(fileName);
	}

	override void visit(AST.StorageClassDeclaration scd)
	{
		import dmd.astenums : STC;

		if (scd.stc & STC.static_)
		{
			enclosing._blockStatic = true;
		}

		scope (exit) enclosing._blockStatic = false;

		if (scd.stc & STC.final_)
		{
			enclosing._blockFinal = true;
		}

		scope (exit) enclosing._blockFinal = false;

		if (!scd.decl)
		{
			return;
		}

		foreach (member; *scd.decl)
		{
			auto sd = member.isStructDeclaration();
			auto ud = member.isUnionDeclaration();

			const finalTokenOffset = (scd.stc & STC.final_)
				? FinalMethod(this).ownFinalOffset(member.loc.fileOffset) : size_t.max;

			if (finalTokenOffset != size_t.max && (ud || sd))
			{
				FinalMethod(this).reportFinal(finalTokenOffset, ud ? MESSAGE.union_i : MESSAGE.struct_i);
			}

			member.accept(this);
		}
	}

	override void visit(AST.TemplateDeclaration td)
	{
		import dmd.astenums : STC;

		if (!td.members)
		{
			return;
		}

		foreach (member; *td.members)
		{
			auto fd = member.isFuncDeclaration();

			const finalTokenOffset = fd && (fd.storage_class & STC.final_)
				? FinalMethod(this).ownFinalOffset(fd.loc.fileOffset) : size_t.max;

			if (finalTokenOffset == size_t.max)
			{
				continue;
			}

			if (enclosing._parent == Parent.class_ || enclosing._parent == Parent.interface_)
			{
				FinalMethod(this).reportFinal(finalTokenOffset, enclosing._parent == Parent.class_
					? MESSAGE.class_t : MESSAGE.interface_t);
			}
		}

	}

	override void visit(AST.ClassDeclaration cd)
	{
		if (enclosing._blockFinal && !enclosing._inFinalClass)
		{
			enclosing._inFinalClass = true;
		}
		else if (enclosing._inFinalClass)
		{
			enclosing._inFinalClass = false;
		}

		visitMembers(Parent.class_, () => super.visit(cd));
		enclosing._inFinalClass = false;
	}

	override void visit(AST.FuncDeclaration fd)
	{
		import dmd.astenums : STC;

		const finalTokenOffset = (fd.storage_class & STC.final_)
			? FinalMethod(this).ownFinalOffset(fd.loc.fileOffset) : size_t.max;

		if (finalTokenOffset != size_t.max)
		{
			FinalMethod(this).checkFinalFunction(fd, finalTokenOffset);
		}

		visitMembers(Parent.function_, () => super.visit(fd));
	}

	override void visit(AST.InterfaceDeclaration id)
	{
		visitMembers(Parent.interface_, () => super.visit(id));
	}

	override void visit(AST.UnionDeclaration ud)
	{
		visitMembers(Parent.union_, () => super.visit(ud));
	}

	override void visit(AST.StructDeclaration sd)
	{
		visitMembers(Parent.struct_, () => super.visit(sd));
	}

	extern (D) private void visitMembers(Parent parent, scope void delegate() visitChildren)
	{
		enclosing._blockStatic = false;
		const wasPrivate = enclosing._private;
		scope (exit) enclosing._private = wasPrivate;
		enclosing._private = false;
		const Parent saved = enclosing._parent;
		enclosing._parent = parent;
		visitChildren();
		enclosing._parent = saved;
	}

	override void visit(AST.VisibilityDeclaration vd)
	{
		if (vd.visibility.kind == Visibility.Kind.private_)
		{
			enclosing._private = true;
		}
		else
			enclosing._private = false;
		
		super.visit(vd);
			enclosing._private = false;
	}

	enum KEY = "dscanner.useless.final";
	enum string MSGB = "Useless final attribute, %s";

	extern(D) static struct MESSAGE
	{
		static immutable struct_i    = "structs cannot be subclassed";
		static immutable union_i     = "unions cannot be subclassed";
		static immutable class_t     = "templated functions declared within a class are never virtual";
		static immutable class_p     = "private functions declared within a class are never virtual";
		static immutable class_f     = "functions declared within a final class are never virtual";
		static immutable class_s     = "static functions are never virtual";
		static immutable interface_t = "templated functions declared within an interface are never virtual";
		static immutable struct_f    = "functions declared within a struct are never virtual";
		static immutable union_f     = "functions declared within an union are never virtual";
		static immutable func_n      = "nested functions are never virtual";
		static immutable func_g      = "global functions are never virtual";
	}

	private static struct EnclosingDeclaration
	{
		bool _private;
		bool _inFinalClass;
		bool _alwaysStatic;
		bool _blockStatic;
		bool _blockFinal;
		Parent _parent = Parent.module_;
	}

	EnclosingDeclaration enclosing;

	private extern (D) static struct FinalMethod
	{
		FinalAttributeChecker analyzer;

		/// Returns the declaration's own `final` offset, or `size_t.max` for an inherited attribute.
		size_t ownFinalOffset(size_t offset)
		{
			import dscanner.analysis.source_range : declarationStart, tokensFrom;

			foreach (token; tokensFrom(analyzer.source, declarationStart(analyzer.source, offset)))
			{
				if (token.start >= offset)
				{
					break;
				}

				if (token.value == TOK.final_)
				{
					return token.start;
				}
			}

			return size_t.max;
		}

		void reportFinal(size_t offset, string reason)
		{
			auto fix = AutoFix.replacement(offset, offset + 6, "", "Remove final attribute");
			analyzer.addErrorMessage([offset, offset + 5], KEY, MSGB.format(reason), [fix]);
		}

		void checkFinalFunction(AST.FuncDeclaration fd, size_t offset)
		{
			const reason = methodFinalReason(fd);

			if (reason.length)
			{
				reportFinal(offset, reason);
			}

			switch (analyzer.enclosing._parent)
			{
				case Parent.struct_: return reportFinal(offset, MESSAGE.struct_f);
				case Parent.union_: return reportFinal(offset, MESSAGE.union_f);
				case Parent.module_: return reportFinal(offset, MESSAGE.func_g);
				case Parent.function_: return reportFinal(offset, MESSAGE.func_n);
				default: return;
			}
		}

		string methodFinalReason(AST.FuncDeclaration fd)
		{
			import dmd.astenums : STC;

			if (analyzer.enclosing._parent == Parent.class_ && analyzer.enclosing._private)
			{
				return MESSAGE.class_p;
			}

			if (fd.storage_class & STC.static_ || analyzer.enclosing._blockStatic)
			{
				return MESSAGE.class_s;
			}

			if (analyzer.enclosing._parent == Parent.class_ && analyzer.enclosing._inFinalClass)
			{
				return MESSAGE.class_f;
			}

			return null;
		}
	}
}

@system unittest
{
	import std.format : format;
	import dscanner.analysis.config : Check, disabledConfig, StaticAnalysisConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, assertAutoFix;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.final_attribute_check = Check.enabled;
	
	assertAnalyzerWarningsDMD(q{
		void foo(){}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		void foo(){void foo(){}}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		struct S{}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		union U{}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		class Foo{public final void foo(){}}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		final class Foo{static struct Bar{}}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		class Foo{private: public final void foo(){}}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		class Foo{private: public: final void foo(){}}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		class Foo{private: public: final void foo(){}}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		class Impl
		{
			private:
			static if (true)
			{
				protected final void _wrap_getSource() {}
			}
		}
	}, sac);

	assertAnalyzerWarningsDMD(q{
		mixin template Impl()
		{
			protected final void mixin_template_can() {}
		}
	}, sac);

	// fail

	assertAnalyzerWarningsDMD(q{
		final void foo(){} /+
		^^^^^ [warn]: %s +/
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.func_g)
	), sac);

	assertAnalyzerWarningsDMD(q{
		void foo(){final void foo(){}} /+
		           ^^^^^ [warn]: %s +/
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.func_n)
	), sac);

	assertAnalyzerWarningsDMD(q{
		void foo()
		{
			static if (true)
			final class A{ private: final protected void foo(){}} /+
			                        ^^^^^ [warn]: %s +/
		}
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.class_f)
	), sac);

	assertAnalyzerWarningsDMD(q{
		final struct Foo{} /+
		^^^^^ [warn]: %s +/
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.struct_i)
	), sac);

	assertAnalyzerWarningsDMD(q{
		final union Foo{} /+
		^^^^^ [warn]: %s +/
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.union_i)
	), sac);

	assertAnalyzerWarningsDMD(q{
		class Foo{private final void foo(){}} /+
		                  ^^^^^ [warn]: %s +/
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.class_p)
	), sac);

	assertAnalyzerWarningsDMD(q{
		class Foo{private: final void foo(){}} /+
		                   ^^^^^ [warn]: %s +/
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.class_p)
	), sac);

	assertAnalyzerWarningsDMD(q{
		interface Foo{final void foo(T)(){}} /+
		              ^^^^^ [warn]: %s +/
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.interface_t)
	), sac);

	assertAnalyzerWarningsDMD(q{
		final class Foo{final void foo(){}} /+
		                ^^^^^ [warn]: %s +/
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.class_f)
	), sac);

	assertAnalyzerWarningsDMD(q{
		private: final class Foo {public: private final void foo(){}} /+
		                                          ^^^^^ [warn]: %s +/
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.class_p)
	), sac);

	assertAnalyzerWarningsDMD(q{
		class Foo {final static void foo(){}} /+
		           ^^^^^ [warn]: %s +/
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.class_s)
	), sac);

	assertAnalyzerWarningsDMD(q{
		class Foo
		{
			void foo(){}
			static: final void foo(){} /+
			        ^^^^^ [warn]: %s +/
		}
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.class_s)
	), sac);

	assertAnalyzerWarningsDMD(q{
		class Foo
		{
			void foo(){}
			static{ final void foo(){}} /+
			        ^^^^^ [warn]: %s +/
			void foo(){}
		}
	}c.format(
		(FinalAttributeChecker!ASTCodegen).MSGB.format((FinalAttributeChecker!ASTCodegen).MESSAGE.class_s)
	), sac);


	assertAnalyzerWarningsDMD(q{
		class Statement
		{
			final class UsesEH{}
			final void comeFrom(){}
		}
	}, sac);

	assertAutoFix(q{
		final void foo(){} // fix
		void foo(){final void foo(){}} // fix
		void foo()
		{
			static if (true)
			final class A{ private: final protected void foo(){}} // fix
		}
		final struct Foo{} // fix
		final union Foo{} // fix
		class Foo{private final void foo(){}} // fix
		class Foo{private: final void foo(){}} // fix
		interface Foo{final void foo(T)(){}} // fix
		final class Foo{final void foo(){}} // fix
		private: final class Foo {public: private final void foo(){}} // fix
		class Foo {final static void foo(){}} // fix
		class Foo
		{
			void foo(){}
			static: final void foo(){} // fix
		}
		class Foo
		{
			void foo(){}
			static{final void foo(){}} // fix
			void foo(){}
		}
	}, q{
		void foo(){} // fix
		void foo(){void foo(){}} // fix
		void foo()
		{
			static if (true)
			final class A{ private: protected void foo(){}} // fix
		}
		struct Foo{} // fix
		union Foo{} // fix
		class Foo{private void foo(){}} // fix
		class Foo{private: void foo(){}} // fix
		interface Foo{void foo(T)(){}} // fix
		final class Foo{void foo(){}} // fix
		private: final class Foo {public: private void foo(){}} // fix
		class Foo {static void foo(){}} // fix
		class Foo
		{
			void foo(){}
			static: void foo(){} // fix
		}
		class Foo
		{
			void foo(){}
			static{void foo(){}} // fix
			void foo(){}
		}
	}, sac);

	// final written on another line, or applied by a label or block
	assertAnalyzerWarningsDMD(q{
		final
		class C1 {}
		class C2
		{
			final
			void f() {}
		}
		struct S1
		{
			final:
			void f() {}
		}
		final { struct S2 {} }
		final:
		struct S3 {}
	}, sac);

	stderr.writeln("Unittest for FinalAttributeChecker passed.");
}
