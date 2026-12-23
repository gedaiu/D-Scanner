//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.function_attributes;

import dscanner.analysis.base;
import dscanner.analysis.source_range : lexFileTokens;
import dmd.astenums : STC, MOD, MODFlags;
import dmd.tokens : Token, TOK;
import std.string : format;

/// Checks placement of function qualifiers and suggests qualifiers for property getters.
extern (C++) final class FunctionAttributeCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"function_attribute_check";

	private enum KEY = "dscanner.confusing.function_attributes";
	private enum CONST_MSG = "Zero-parameter '@property' function should be marked 'const', 'inout', or 'immutable'.";
	private enum ABSTRACT_MSG = "'abstract' attribute is redundant in interface declarations";
	private enum RETURN_MSG = "'%s' is not an attribute of the return type. Place it after the parameter "
		~ "list to clarify.";

	bool inInterface = false;
	bool inAggregate = false;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
		attributes.tokens = lexFileTokens(fileName);
	}

	mixin visitAggregate!(AST.InterfaceDeclaration, true);
	mixin visitAggregate!(AST.ClassDeclaration);
	mixin visitAggregate!(AST.StructDeclaration);
	mixin visitAggregate!(AST.UnionDeclaration);

	private template visitAggregate(NodeType, bool isInterface = false)
	{
		override void visit(NodeType node)
		{
			immutable bool oldInAggregate = inAggregate;
			scope (success) inAggregate = oldInAggregate;
			immutable bool oldInInterface = inInterface;
			scope (success) inInterface = oldInInterface;

			inAggregate = !attributes.isStaticAggregate(node.loc.linnum, node.loc.charnum);
			inInterface = isInterface;
			super.visit(node);

		}
	}

	override void visit(AST.FuncDeclaration fd)
	{
		import std.range : front;

		super.visit(fd);

		if (fd.type is null)
		{
			return;
		}

		if (inInterface && (fd.storage_class & STC.abstract_))
		{
			auto header = declarationHeader(attributes.tokensFromLine(fd.loc.linnum), TOK.leftCurly);
			const offset = header.tokens[header.lastTokenIndex(TOK.abstract_)].loc.fileOffset;

			addErrorMessage(
				[offset, offset + "abstract".length], KEY, ABSTRACT_MSG,
				[AutoFix.replacement(offset, offset + 8, "", "Remove `abstract` attribute")]
			);

			return;
		}

		auto tf = fd.type.isTypeFunction();

		if (!inAggregate || !tf)
		{
			return;
		}

		const bodyStartToken = fd.fbody is null ? TOK.semicolon : TOK.leftCurly;

		auto funcTokens = declarationHeader(attributes.tokensAfterName(fd.loc.fileOffset), bodyStartToken);

		void checkProperty()
		{
			bool isStatic = (fd.storage_class & STC.static_) > 0;
			bool isZeroParamProperty = tf.isProperty() && tf.parameterList.parameters.length == 0;

			if (isStatic || !isZeroParamProperty || !funcTokens.hasPropertyAttribute())
			{
				return;
			}

			string funcName = fd.ident is null ? "" : cast(string) fd.ident.toString();
			ulong fileOffset = cast(ulong) fd.loc.fileOffset;
			ulong[2] index = [fileOffset, fileOffset + funcName.length];
			ulong charNum = cast(ulong) fd.loc.charnum;
			ulong[2] columns = [charNum, charNum + funcName.length];
			const closingParenthesis = funcTokens.tokens[funcTokens.firstTokenIndex(TOK.rightParenthesis)];
			const parametersEnd = closingParenthesis.loc.fileOffset + 1;
			addErrorMessage(
				Message.Diagnostic.from(fileName, index, fd.loc.linnum, columns, CONST_MSG), KEY,
				[
					AutoFix.insertionAt(parametersEnd, " const", "Mark function `const`"),
					AutoFix.insertionAt(parametersEnd, " inout", "Mark function `inout`"),
					AutoFix.insertionAt(parametersEnd, " immutable", "Mark function `immutable`"),
				]
			);
		}

		string storageTok = AttributeTokens.getConstLikeStorage(tf.mod);

		if (storageTok is null)
		{
			return checkProperty();
		}

		bool hasConstLikeAttribute = funcTokens.qualifierIndex() < funcTokens.tokens.length;

		if (hasConstLikeAttribute)
		{
			return;
		}

		auto funcRange = declarationHeader(attributes.tokensFromLine(fd.loc.linnum), TOK.semicolon);
		auto constLikeToken = funcRange.tokens[funcRange.qualifierIndex()];

		const modifier = constLikeToken.value == TOK.const_ ? " const"
			: constLikeToken.value == TOK.inout_ ? " inout" : " immutable";

		auto funcEndToken = funcRange.tokens[funcRange.lastTokenIndex(TOK.rightParenthesis)];
		AutoFix[] fixes;
		fixes ~= AutoFix
			.replacement(constLikeToken.loc.fileOffset, constLikeToken.loc.fileOffset + modifier.length,
				"", "Move" ~ modifier ~ " after parameter list")
			.concat(AutoFix.insertionAt(funcEndToken.loc.fileOffset + 1, modifier));

		auto parensToken = funcRange.tokens[funcRange.firstTokenIndex(TOK.leftParenthesis) - 1];
		fixes ~= AutoFix.replacement(constLikeToken.loc.fileOffset + modifier.length - 1,
				constLikeToken.loc.fileOffset + modifier.length, "(", "Make return type" ~ modifier)
			.concat(AutoFix.insertionAt(parensToken.loc.fileOffset - 1, ")"));

		addErrorMessage([constLikeToken.loc.fileOffset, constLikeToken.loc.fileOffset + modifier.length - 1],
			KEY, RETURN_MSG.format(storageTok), fixes);
	}

	private extern (D) static struct AttributeTokens
	{
		Token[] tokens;

		Token[] tokensFromLine(uint line)
		{
			foreach (index, token; tokens)
			{
				if (token.loc.linnum >= line)
				{
					return tokens[index .. $];
				}
			}

			return null;
		}

		Token[] tokensAfterName(size_t offset)
		{
			foreach (index, token; tokens)
			{
				if (token.loc.fileOffset > offset)
				{
					return tokens[index .. $];
				}
			}

			return null;
		}

		bool isStaticAggregate(uint lineNum, uint charNum)
		{
			foreach (token; tokens)
			{
				if (token.loc.linnum == lineNum && token.loc.charnum <= charNum && token.value == TOK.static_)
				{
					return true;
				}
			}

			return false;
		}

		static string getConstLikeStorage(MOD mod)
		{
			if (mod & MODFlags.const_)
			{
				return "const";
			}

			if (mod & MODFlags.immutable_)
			{
				return "immutable";
			}

			if (mod & MODFlags.wild)
			{
				return "inout";
			}

			return null;
		}
	}

	AttributeTokens attributes;
}

private FunctionHeader declarationHeader(Token[] tokens, TOK terminator)
{
	foreach (index, token; tokens)
	{
		if (token.value == TOK.leftCurly || token.value == terminator)
		{
			return FunctionHeader(tokens[0 .. index]);
		}
	}

	return FunctionHeader(tokens);
}

private struct FunctionHeader
{
	Token[] tokens;

	size_t firstTokenIndex(TOK value)
	{
		foreach (index, token; tokens)
		{
			if (token.value == value)
			{
				return index;
			}
		}

		return tokens.length;
	}

	size_t lastTokenIndex(TOK value)
	{
		foreach_reverse (index, token; tokens)
		{
			if (token.value == value)
			{
				return index;
			}
		}

		return tokens.length;
	}

	size_t qualifierIndex()
	{
		foreach (index, token; tokens)
		{
			if (token.value == TOK.const_ || token.value == TOK.inout_ || token.value == TOK.immutable_)
			{
				return index;
			}
		}

		return tokens.length;
	}

	bool hasPropertyAttribute()
	{
		bool sawProperty;

		foreach_reverse (token; tokens)
		{
			if (token.value == TOK.rightParenthesis)
			{
				break;
			}

			if (sawProperty && token.value == TOK.at)
			{
				return true;
			}

			sawProperty = sawProperty || (token.ident !is null && token.ident.toString() == "property");
		}

		return false;
	}
}

unittest
{
	import dscanner.analysis.config : Check, disabledConfig, StaticAnalysisConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD, assertAutoFix;
	import std.stdio : stderr;
	import std.format : format;
	import dmd.astcodegen : ASTCodegen;

	StaticAnalysisConfig sac = disabledConfig();
	sac.function_attribute_check = Check.enabled;

	assertAnalyzerWarningsDMD(q{
		int foo() @property { return 0; }

		class ClassName {
			const int confusingConst() { return 0; } /+
			^^^^^ [warn]: %s +/
			int bar() @property { return 0; } /+
			    ^^^ [warn]: Zero-parameter '@property' function should be marked 'const', 'inout', or 'immutable'. +/
			static int barStatic() @property { return 0; }
			int barConst() const @property { return 0; }
		}

		struct StructName {
			int bar() @property { return 0; } /+
			    ^^^ [warn]: Zero-parameter '@property' function should be marked 'const', 'inout', or 'immutable'. +/
			static int barStatic() @property { return 0; }
			int barConst() const @property { return 0; }
		}

		union UnionName {
			int bar() @property { return 0; } /+
			    ^^^ [warn]: Zero-parameter '@property' function should be marked 'const', 'inout', or 'immutable'. +/
			static int barStatic() @property { return 0; }
			int barConst() const @property { return 0; }
		}

		interface InterfaceName {
			int bar() @property; /+
			    ^^^ [warn]: Zero-parameter '@property' function should be marked 'const', 'inout', or 'immutable'. +/
			static int barStatic() @property { return 0; }
			int barConst() const @property;
			abstract int method(); /+
			^^^^^^^^ [warn]: 'abstract' attribute is redundant in interface declarations +/
		}
	}c.format(
		FunctionAttributeCheck!ASTCodegen.RETURN_MSG.format("const"),
	), sac);

	// Test taken from phobos / utf.d, shouldn't warn
	assertAnalyzerWarningsDMD(q{
		static struct R
		{
			@safe pure @nogc nothrow:
			this(string s) { this.s = s; }
			@property bool empty() { return idx == s.length; }
			@property char front() { return s[idx]; }
			void popFront() { ++idx; }
			size_t idx;
			string s;
		}
	}c, sac);

	assertAutoFix(q{
		int foo() @property { return 0; }

		class ClassName {
			const int confusingConst() { return 0; } // fix:0
			const int confusingConst() { return 0; } // fix:1

			int bar() @property { return 0; } // fix:0
			int bar() @property { return 0; } // fix:1
			int bar() @property { return 0; } // fix:2
		}

		struct StructName {
			int bar() @property { return 0; } // fix:0
		}

		union UnionName {
			int bar() @property { return 0; } // fix:0
		}

		interface InterfaceName {
			int bar() @property; // fix:0

			abstract int method(); // fix
		}
	}c, q{
		int foo() @property { return 0; }

		class ClassName {
			int confusingConst() const { return 0; } // fix:0
			const(int) confusingConst() { return 0; } // fix:1

			int bar() const @property { return 0; } // fix:0
			int bar() inout @property { return 0; } // fix:1
			int bar() immutable @property { return 0; } // fix:2
		}

		struct StructName {
			int bar() const @property { return 0; } // fix:0
		}

		union UnionName {
			int bar() const @property { return 0; } // fix:0
		}

		interface InterfaceName {
			int bar() const @property; // fix:0

			int method(); // fix
		}
	}c, sac);

	stderr.writeln("Unittest for ObjectConstCheck passed.");
}
