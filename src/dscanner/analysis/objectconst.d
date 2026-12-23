//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.objectconst;

import dscanner.analysis.base;
import dscanner.analysis.helpers;
import std.stdio;

/// Checks qualifiers on equality, comparison, hashing and string conversion methods.
extern(C++) final class ObjectConstCheck(AST) : BaseAnalyzerDmd
{
	mixin AnalyzerInfo!"object_const_check";
	alias visit = BaseAnalyzerDmd.visit;

	extern(D) this(string fileName)
	{
		super(fileName);
	}

	void visitAggregate(AST.AggregateDeclaration ad)
	{
		import dmd.astenums : MODFlags, STC;

		if (!ad.members)
		{
			return;
		}

		void visitMember(AST.Dsymbol member, AST.StorageClassDeclaration storage)
		{
			auto function_ = member.isFuncDeclaration();

			const isEnabled = function_ && !(function_.storage_class & STC.disable);

			if (isEnabled && ObjectMethod.isInteresting(function_.ident.toString())
				&& !ObjectMethod.isConstFunc(function_, storage))
			{
				addErrorMessage(nameRange(function_), KEY,
					"Methods 'opCmp', 'toHash', 'opEquals', 'opCast', and/or 'toString' are non-const.");
			}

			member.accept(this);
		}

		void visitStorage(AST.StorageClassDeclaration storage)
		{
			foreach (symbol; *storage.decl)
			{
				visitMember(symbol, storage);
			}
		}

		foreach (member; *ad.members)
		{
			auto storage = member.isStorageClassDeclaration();

			if (storage is null)
			{
				visitMember(member, null);
				continue;
			}

			visitStorage(storage);
		}
	}

	override void visit(AST.ClassDeclaration cd)
	{
		visitAggregate(cd);	
	}

	override void visit(AST.StructDeclaration sd)
	{
		visitAggregate(sd);
	}

	override void visit(AST.InterfaceDeclaration id)
	{
		visitAggregate(id);
	}

	override void visit(AST.UnionDeclaration ud)
	{
		visitAggregate(ud);
	}

	private enum KEY = "dscanner.suspicious.object_const";

	AST.AggregateDeclaration deleteme;

	private extern (D) static struct ObjectMethod
	{
		static bool isInteresting(const char[] name)
		{
			return name == "opCmp" || name == "toHash" || name == "opEquals"
				|| name == "toString" || name == "opCast";
		}

		/// Recognizes `const`, `immutable` and `inout` functions, including enclosing attributes.
		static bool isConstFunc(AST.FuncDeclaration fd, AST.StorageClassDeclaration scd = null)
		{
			import dmd.astenums : MODFlags, STC;
			import std.algorithm : among;

			if (scd && (scd.stc & (STC.const_ | STC.immutable_ | STC.wild)))
			{
				return true;
			}

			return fd.type && fd.type.mod.among!(MODFlags.const_, MODFlags.immutable_, MODFlags.wild);
		}
	}
}

unittest
{
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import std.format : format;

	enum expectedMessage = "Methods 'opCmp', 'toHash', 'opEquals', 'opCast', and/or 'toString' are non-const.";

	StaticAnalysisConfig sac = disabledConfig();
	sac.object_const_check = Check.enabled;
	assertAnalyzerWarningsDMD(q{
		void testConsts()
		{
			// Will be ok because all are declared const/immutable
			class Cat
			{
				const bool opEquals(Object a, Object b) // ok
				{
					return true;
				}

				const int opCmp(Object o) // ok
				{
					return 1;
				}

				immutable hash_t toHash() // ok
				{
					return 0;
				}

				const string toString() // ok
				{
					return "Cat";
				}
			}

			class Bat
			{
				const: override string toString() { return "foo"; } // ok
			}

			class Fox
			{
				inout { override string toString() { return "foo"; } } // ok
			}

			class Rat
			{
				bool opEquals(Object a, Object b) @disable; // ok
			}

			class Ant
			{
				@disable bool opEquals(Object a, Object b); // ok
			}

			// Will warn, because none are const
			class Dog
			{
				bool opEquals(Object a, Object b) /+
				     ^^^^^^^^ [warn]: %s +/
				{
					return true;
				}

				int opCmp(Object o) /+
				    ^^^^^ [warn]: Methods 'opCmp', 'toHash', 'opEquals', 'opCast', and/or 'toString' are non-const. +/
				{
					return 1;
				}

				hash_t toHash() /+
				       ^^^^^^ [warn]: %s +/
				{
					return 0;
				}

				string toString() /+
				       ^^^^^^^^ [warn]: %s +/
				{
					return "Dog";
				}
			}
		}
	}c.format(
		expectedMessage,
		expectedMessage,
		expectedMessage,
	), sac);

	stderr.writeln("Unittest for ObjectConstCheck passed.");
}
