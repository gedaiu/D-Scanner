// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.properly_documented_public_functions;

import dscanner.analysis.base;
import dscanner.analysis.source_range : findIdentifier, typeBeforeName;
import std.format : format;
import std.range.primitives;
import std.conv : to;
import std.algorithm.searching : canFind;
import dmd.astcodegen;
import dmd.dsymbol : Visibility;

/// Checks that public function documentation matches the parameters, return value and thrown exceptions.
extern(C++) final class ProperlyDocumentedPublicFunctions(AST) : BaseAnalyzerDmd
{
	enum string MISSING_PARAMS_KEY = "dscanner.style.doc_missing_params";
	enum string MISSING_PARAMS_MESSAGE = "Parameter %s isn't documented in the `Params` section.";
	enum string MISSING_TEMPLATE_PARAMS_MESSAGE
		= "Template parameters %s isn't documented in the `Params` section.";

	enum string NON_EXISTENT_PARAMS_KEY = "dscanner.style.doc_non_existing_params";
	enum string NON_EXISTENT_PARAMS_MESSAGE = "Documented parameter %s isn't a function parameter.";

	enum string MISSING_RETURNS_KEY = "dscanner.style.doc_missing_returns";
	enum string MISSING_RETURNS_MESSAGE = "A public function needs to contain a `Returns` section.";

	enum string MISSING_THROW_KEY = "dscanner.style.doc_missing_throw";
	enum string MISSING_THROW_MESSAGE = "An instance of `%s` is thrown but not documented in the `Throws` section";

	mixin AnalyzerInfo!"properly_documented_public_functions";
	alias visit = BaseAnalyzerDmd.visit;

	extern(D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.Module m)
	{
		super.visit(m);
		postCheckSeenDdocParams();
	}

	override void visit(AST.Catch c)
	{

		signature.thrown = SignatureDocumentation.withoutName(signature.thrown, to!string(c.type.toChars()));
		super.visit(c);
	}

	// without semantic analysis, the visibility is only known from the enclosing VisibilityDeclaration
	private Visibility.Kind effectiveVisibility(Visibility.Kind own)
	{
		return own == Visibility.Kind.undefined ? blockVisibility : own;
	}

	override void visit(AST.VisibilityDeclaration visibilityDecl)
	{
		const outerVisibility = blockVisibility;
		blockVisibility = visibilityDecl.visibility.kind;
		scope (exit)
			blockVisibility = outerVisibility;

		super.visit(visibilityDecl);
	}

	override void visit(AST.ThrowStatement t)
	{
		AST.NewExp ne = t.exp.isNewExp();

		if (ne)
		{
			signature.thrown ~= to!string(ne.newtype.toChars());
		}
	
		super.visit(t);
	}

	override void visit(AST.CallExp call)
	{
		const enforced = enforcedExceptionType!AST(call.e1);

		if (enforced !is null)
		{
			signature.thrown ~= enforced;
		}

		super.visit(call);
	}

	override void visit(AST.FuncDeclaration d)
	{
		nestedFunc++;
		scope (exit)
			nestedFunc--;

		import std.stdio : writeln;
		import std.conv : to;
		import std.algorithm.searching : canFind;
		import dmd.dsymbol : Visibility;
		import dmd.mtype : Type;
		import ddoc.comments : parseComment;

		const isPublic = effectiveVisibility(d.visibility.kind) == Visibility.Kind.public_;

		const hasPublicDocs = isPublic && d.comment !is null;

		if (!hasPublicDocs || d.fbody is null || nestedFunc != 1)
		{
			return super.visit(d);
		}

		signature.thrown.length = 0;
		auto tf = d.type.isTypeFunction();

		auto comment = setLastDdocParams(d, DdocSection.ddocText(d.comment));
		checkDdocParams(d, DocumentedParameters.parameterNames(tf), null);

		const isMissingReturns = tf && tf.next != Type.tvoid && d.comment
			&& !comment.isDitto && DdocSection.sectionNamed(comment, "Returns") is null;

		if (isMissingReturns)
		{
			const typeRange = typeBeforeName(source, nameRange(d)[0]);
			const hasType = typeRange[0] != size_t.max;
			addErrorMessage(hasType ? typeRange : nameRange(d), MISSING_RETURNS_KEY, MISSING_RETURNS_MESSAGE);
		}

		super.visit(d);

		if (signature.thrown.length && !hasThrowSection(DdocSection.ddocText(d.comment)))
		{
			foreach (exception; signature.thrown)
			{
				addErrorMessage(nameRange(d), MISSING_THROW_KEY, MISSING_THROW_MESSAGE.format(exception));
			}
		}
	}

	override void visit(AST.TemplateDeclaration d)
	{
		import dmd.dsymbol : Visibility;
		import ddoc.comments : parseComment;
		import std.algorithm.searching : canFind;

		if (d.comment is null)
		{
			return;
		}

		// Nested public templates can inherit visibility without an explicit visibility attribute.
		const isNested = withinTemplate && d.visibility.kind == Visibility.Kind.undefined;
		const isPublic = !isNested && effectiveVisibility(d.visibility.kind) == Visibility.Kind.public_;

		if (!isNested && !isPublic)
		{
			return;
		}

		if (isPublic)
		{
			setLastDdocParams(d, DdocSection.ddocText(d.comment));
			withinTemplate = true;
			signature.funcParams.length = 0;
			signature.templateParams.length = 0;
		}

		signature.templateParams.reserve(signature.templateParams.length + d.origParameters.length);

		foreach (p; *d.origParameters)
		{
			if (!canFind(signature.templateParams, to!string(p.ident.toString())))
			{
				signature.templateParams ~= to!string(p.ident.toString());
		}
			}

		super.visit(d);

		if (isPublic)
		{
			withinTemplate = false;
			checkDdocParams(d, signature.funcParams, signature.templateParams);
		}
	}

	/// For `foo(T)(T x)`, documenting `x` also accounts for `T`.
	override bool visitEponymousMember(AST.TemplateDeclaration d)
	{
		import ddoc.comments : parseComment;
		import std.algorithm.searching : canFind;

		auto onemember = eponymousMember(d);

		if (!onemember)
		{
			return false;
		}

		auto fd = onemember.isFuncDeclaration();

		if (!fd)
		{
			auto variable = onemember.isVarDeclaration();
			return onemember.isAggregateDeclaration() !is null || (variable && !d.constraint && variable._init);
		}

		auto tf = fd.type.isTypeFunction();

		if (!tf)
		{
			return true;
		}

		const comment = parseComment(DdocSection.ddocText(d.comment), null);
		const paramSection = DdocSection.sectionNamed(comment, "Params");
		const documentedNames = DdocSection.namesIn(paramSection);
		signature.funcParams.reserve(signature.funcParams.length + tf.parameterList.length);

		void recordParameter(string name)
		{
			if (paramSection !is null && !documentedNames.canFind(name) && !signature.funcParams.canFind(name))
			{
				signature.funcParams ~= name;
			}

			lastSeenFun.params[name] = true;
		}

		foreach (_, p; tf.parameterList)
		{
			if (p.ident)
			{
				recordParameter(to!string(p.ident.toString()));
			}

			auto ti = p.type.isTypeIdentifier();

			if (!ti)
			{
				continue;
			}

			const name = to!string(ti.ident.toString());
			signature.templateParams = SignatureDocumentation.withoutName(signature.templateParams, name);
			lastSeenFun.params[name] = true;
		}

		return true;
	}

	extern(D) auto setLastDdocParams(AST.Dsymbol declaration, string commentText)
	{
		import ddoc.comments : parseComment;

		const comment = parseComment(commentText, null);

		const paramSection = DdocSection.sectionNamed(comment, "Params");

		if (withinTemplate && paramSection !is null)
		{
			lastSeenFun.ddocParams ~= DdocSection.namesIn(paramSection);
		}

		if (withinTemplate || comment.isDitto)
		{
			return comment;
		}

		postCheckSeenDdocParams();
		auto ddocParams = DdocSection.namesIn(paramSection);
		lastSeenFun = Function(active: true, nameRange(declaration), ddocParams);

		return comment;
	}

	/// Checks the function and template parameter names against the declaration's Ddoc.
	extern(D) void checkDdocParams(AST.Dsymbol declaration, string[] params, string[] templateParams)
	{
		if (lastSeenFun.active)
		{
			DocumentedParameters(this).checkDocumentedNames(declaration, params, MISSING_PARAMS_MESSAGE);
		}

		checkDdocParams(declaration, templateParams);
	}

	extern (D) void checkDdocParams(AST.Dsymbol declaration, string[] templateParams)
	{
		DocumentedParameters(this).checkDocumentedNames(declaration, templateParams, MISSING_TEMPLATE_PARAMS_MESSAGE);
	}

	/// Range of the parameter `name` in the parameter lists following the declared name.
	extern(D) size_t[2] parameterRange(AST.Dsymbol declaration, string name)
	{
		const parameter = findIdentifier(source, nameRange(declaration)[1], name);
		return [parameter.start, parameter.end];
	}

	extern(D) bool hasThrowSection(string commentText)
	{
		import std.algorithm.searching : canFind;
		import ddoc.comments : parseComment;

		const comment = parseComment(commentText, null);
		return comment.isDitto || DdocSection.sectionNamed(comment, "Throws") !is null;
	}
	
	void postCheckSeenDdocParams()
	{
		import std.format : format;

		if (!lastSeenFun.active)
		{
			return;
		}

		foreach (p; lastSeenFun.ddocParams)
		{
			if (p in lastSeenFun.params)
			{
				continue;
			}

			addErrorMessage(lastSeenFun.nameRange, NON_EXISTENT_PARAMS_KEY, NON_EXISTENT_PARAMS_MESSAGE.format(p));
		}

		lastSeenFun.active = false;
	}

	int nestedFunc;
	int withinTemplate;
	Visibility.Kind blockVisibility = Visibility.Kind.public_;

	static struct Function
	{
		bool active;
		size_t[2] nameRange;
		// All params documented
		const(string)[] ddocParams;
		// Stores actual function params that are also documented
		bool[string] params;
	}

	Function lastSeenFun;

	private extern (D) static struct SignatureDocumentation
	{
		string[] funcParams;
		string[] templateParams;
		string[] thrown;

		static string[] withoutName(string[] names, string omitted)
		{
			import std.array : appender;

			auto kept = appender!(string[])();

			foreach (name; names)
			{
				if (name != omitted)
				{
					kept.put(name);
				}
			}

			return kept.data;
		}
	}

	SignatureDocumentation signature;

	private extern (D) static struct DocumentedParameters
	{
		ProperlyDocumentedPublicFunctions analyzer;

		// d.parameters is populated only after semantic analysis.
		static string[] parameterNames(AST.TypeFunction signature)
		{
			if (!signature)
			{
				return null;
			}

			string[] names;
			names.reserve(signature.parameterList.length);

			foreach (_, parameter; signature.parameterList)
			{
				if (parameter.ident)
				{
					names ~= to!string(parameter.ident.toString());
				}
			}

			return names;
		}

		void checkDocumentedNames(AST.Dsymbol declaration, string[] templateParams, string missingMessage)
		{
			import std.algorithm.searching : canFind;

			foreach (p; templateParams)
			{
				if (!analyzer.lastSeenFun.ddocParams.canFind(p))
				{
					analyzer.addErrorMessage(analyzer.parameterRange(declaration, p), MISSING_PARAMS_KEY,
						format(missingMessage, p));
					continue;
				}

				analyzer.lastSeenFun.params[p] = true;
			}
		}
	}
}

import ddoc.sections : Section;
import ddoc.types : Comment;

private struct DdocSection
{
	static const(Section)* sectionNamed(const Comment comment, string name)
	{
		foreach (ref section; comment.sections)
		{
			if (section.name == name)
			{
				return &section;
			}
		}

		return null;
	}

	static string[] namesIn(const(Section)* section)
	{
		if (section is null)
		{
			return null;
		}

		auto names = new string[section.mapping.length];

		foreach (index, entry; section.mapping)
		{
			names[index] = entry[0];
		}

		return names;
	}

	/// Returns: the text of a dmd doc comment without the indentation shared by its lines, as libddoc expects
	static string ddocText(const(char)* comment)
	{
		import std.algorithm.comparison : min;
		import std.array : join;
		import std.string : lineSplitter, strip, stripLeft;

		const text = to!string(comment);
		size_t indent = size_t.max;

		foreach (line; text.lineSplitter)
		{
			if (line.strip.length > 0)
			{
				indent = min(indent, cast(ptrdiff_t) line.length - line.stripLeft.length);
			}
		}

		if (indent == 0 || indent == size_t.max)
		{
			return text;
		}

		import std.array : appender;

		auto lines = appender!(string[])();

		foreach (line; text.lineSplitter)
		{
			lines.put(line.length < indent ? line.stripLeft : line[indent .. $]);
		}

		return lines.data.join("\n");
	}
}

/// Returns: the exception type thrown by an `enforce` callee, or `null` when `callee` is not `enforce`
private string enforcedExceptionType(AST)(AST.Expression callee)
{
	auto identifier = callee.isIdentifierExp();

	if (identifier !is null)
	{
		return identifier.ident.toString() == "enforce" ? "Exception" : null;
	}

	auto scopeExp = callee.isScopeExp();
	auto instance = scopeExp is null ? null : scopeExp.sds.isTemplateInstance();

	if (instance is null || instance.name.toString() != "enforce")
	{
		return null;
	}

	if (instance.tiargs is null || instance.tiargs.length == 0)
	{
		return null;
	}

	return to!string((*instance.tiargs)[0].toChars());
}

version(unittest)
{
	import std.stdio : stderr;
	import std.format : format;
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;
}

// missing params
unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
		/**
		Some text
		*/
		void foo(int k){} /+
		             ^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_PARAMS_MESSAGE.format("k")
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
		/**
		Some text
		*/
		void foo(int K)(){} /+
		             ^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("K")
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
		/**
		Some text
		*/
		struct Foo(Bar){} /+
		           ^^^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("Bar")
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
		/**
		Some text
		*/
		class Foo(Bar){} /+
		          ^^^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("Bar")
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
		/**
		Some text
		*/
		template Foo(Bar){} /+
		             ^^^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("Bar")
	), sac, AnalysisPhase.semantic);


	// test no parameters
	assertAnalyzerWarnings(q{
		/** Some text */
		void foo(){}
	}c, sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
		/** Some text */
		struct Foo(){}
	}c, sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
		/** Some text */
		class Foo(){}
	}c, sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
		/** Some text */
		template Foo(){}
	}c, sac, AnalysisPhase.semantic);

}

// missing returns (only functions)
unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
		/**
		Some text
		*/
		int foo(){ return 0; } /+
		^^^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_RETURNS_MESSAGE,
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
		/**
		Some text
		*/
		auto foo(){ return 0; } /+
		^^^^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_RETURNS_MESSAGE,
	), sac, AnalysisPhase.semantic);
}

// ignore private
unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
		/**
		Some text
		*/
		private void foo(int k){}
	}c, sac, AnalysisPhase.semantic);

	// with block
	assertAnalyzerWarnings(q{
	private:
		/**
		Some text
		*/
		private void foo(int k){}
		///
		public int bar(){ return 0; } /+
		       ^^^ [warn]: %s +/
	public:
		///
		int foobar(){ return 0; } /+
		^^^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_RETURNS_MESSAGE,
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_RETURNS_MESSAGE,
	), sac, AnalysisPhase.semantic);

	// with block (template)
	assertAnalyzerWarnings(q{
	private:
		/**
		Some text
		*/
		private template foo(int k){}
		///
		public template bar(T){} /+
		                    ^ [warn]: %s +/
	public:
		///
		template foobar(T){} /+
		                ^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("T"),
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("T"),
	), sac, AnalysisPhase.semantic);

	// with block (struct)
	assertAnalyzerWarnings(q{
	private:
		/**
		Some text
		*/
		private struct foo(int k){}
		///
		public struct bar(T){} /+
		                  ^ [warn]: %s +/
	public:
		///
		struct foobar(T){} /+
		              ^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("T"),
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("T"),
	), sac, AnalysisPhase.semantic);
}

// test parameter names
unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
/**
 * Description.
 *
 * Params:
 *
 * Returns:
 * A long description.
 */
int foo(int k){ return 0; } /+
            ^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_PARAMS_MESSAGE.format("k")
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/**
 * Description.
 *
 * Params:
 *
 * Returns:
 * A long description.
 */
int foo(int k) => k; /+
            ^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_PARAMS_MESSAGE.format("k")
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/**
Description.

Params:
val =  A stupid parameter
k = A stupid parameter

Returns:
A long description.
*/
int foo(int k){ return 0; } /+
    ^^^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).NON_EXISTENT_PARAMS_MESSAGE.format("val")
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/**
Description.

Params:

Returns:
A long description.
*/
int foo(int k){ return 0; } /+
            ^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_PARAMS_MESSAGE.format("k")
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/**
Description.

Params:
foo =  A stupid parameter
bad =  A stupid parameter (does not exist)
foobar  = A stupid parameter

Returns:
A long description.
*/
int foo(int foo, int foobar){ return 0; } /+
    ^^^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).NON_EXISTENT_PARAMS_MESSAGE.format("bad")
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/**
Description.

Params:
foo =  A stupid parameter
bad =  A stupid parameter (does not exist)
foobar  = A stupid parameter

Returns:
A long description.
*/
struct foo(int foo, int foobar){} /+
       ^^^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).NON_EXISTENT_PARAMS_MESSAGE.format("bad")
	), sac, AnalysisPhase.semantic);

	// properly documented
	assertAnalyzerWarnings(q{
/**
Description.

Params:
foo =  A stupid parameter
bar  = A stupid parameter

Returns:
A long description.
*/
int foo(int foo, int bar){ return 0; }
	}c, sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/**
Description.

Params:
foo =  A stupid parameter
bar  = A stupid parameter

Returns:
A long description.
*/
struct foo(int foo, int bar){}
	}c, sac, AnalysisPhase.semantic);
}

// support ditto
unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
/**
 * Description.
 *
 * Params:
 * k =  A stupid parameter
 *
 * Returns:
 * A long description.
 */
int foo(int k){ return 0; }

/// ditto
int bar(int k){ return 0; }
	}c, sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/**
 * Description.
 *
 * Params:
 * k =  A stupid parameter
 * K =  A stupid parameter
 *
 * Returns:
 * A long description.
 */
int foo(int k){ return 0; }

/// ditto
struct Bar(K){}
	}c, sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/**
 * Description.
 *
 * Params:
 * k =  A stupid parameter
 * f =  A stupid parameter
 *
 * Returns:
 * A long description.
 */
int foo(int k){ return 0; }

/// ditto
int bar(int f){ return 0; }
	}c, sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/**
 * Description.
 *
 * Params:
 * k =  A stupid parameter
 *
 * Returns:
 * A long description.
 */
int foo(int k){ return 0; }

/// ditto
int bar(int bar){ return 0; } /+
            ^^^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_PARAMS_MESSAGE.format("bar")
	), sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/**
 * Description.
 *
 * Params:
 * k =  A stupid parameter
 * bar =  A stupid parameter
 * f =  A stupid parameter
 *
 * Returns:
 * A long description.
 * See_Also:
 *	$(REF takeExactly, std,range)
 */
int foo(int k){ return 0; } /+
    ^^^ [warn]: %s +/

/// ditto
int bar(int bar){ return 0; }
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).NON_EXISTENT_PARAMS_MESSAGE.format("f")
	), sac, AnalysisPhase.semantic);
}

 // check correct ddoc headers
unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
/++
	Counts elements in the given
	$(REF_ALTTEXT forward range, isForwardRange, std,range,primitives)
	until the given predicate is true for one of the given $(D needles).

	Params:
		val  =  A stupid parameter

	Returns: Awesome values.
  +/
string bar(string val){ return ""; }
	}c, sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/++
	Counts elements in the given
	$(REF_ALTTEXT forward range, isForwardRange, std,range,primitives)
	until the given predicate is true for one of the given $(D needles).

	Params:
		val  =  A stupid parameter

	Returns: Awesome values.
  +/
template bar(string val){}
	}c, sac, AnalysisPhase.semantic);

}

unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
/**
 * Ddoc for the inner function appears here.
 * This function is declared this way to allow for multiple variable-length
 * template argument lists.
 * ---
 * abcde!("a", "b", "c")(100, x, y, z);
 * ---
 * Params:
 *    Args = foo
 *    U = bar
 *    T = barr
 *    varargs = foobar
 *    t = foo
 * Returns: bar
 */
template abcde(Args ...) {
	///
	auto abcde(T, U...)(T t, U varargs) {
		/// ....
	}
}
	}c, sac, AnalysisPhase.semantic);
}

// Don't force the documentation of the template parameter if it's a used type in the parameter list
unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
/++
An awesome description.

Params:
	r =  an input range.

Returns: Awesome values.
+/
string bar(R)(R r){}
	}c, sac, AnalysisPhase.semantic);

	assertAnalyzerWarnings(q{
/++
An awesome description.

Params:
	r =  an input range.

Returns: Awesome values.
+/
string bar(P, R)(R r){} /+
           ^ [warn]: %s +/
	}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("P")
	), sac, AnalysisPhase.semantic);
}

// https://github.com/dlang-community/D-Scanner/issues/601
unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
	void put(Range)(Range items) if (canPutConstRange!Range)
	{
		alias p = put!(Unqual!Range);
		p(items);
	}
	}, sac, AnalysisPhase.semantic);
}

unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
    /++
    An awesome description.

    Params:
	    items = things to put.

    Returns: Awesome values.
    +/
	void put(Range)(const(Range) items) if (canPutConstRange!Range)
	{}
	}, sac, AnalysisPhase.semantic);
}

unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
class AssertError : Error
{
    this(string msg) { super(msg); }
}

/++
Throw but likely catched.
+/
void bar1(){
	try{throw new Exception("bla");throw new Error("bla");}
	catch(Exception){} catch(Error){}}

/++
Simple case
+/
	void bar2(){throw new Exception("bla");} /+
	     ^^^^ [warn]: %s +/

/++
Supposed to be documented

Throws: Exception if...
+/
void bar3(){throw new Exception("bla");}

/++
rethrow
+/
void bar4(){try throw new Exception("bla"); catch(Exception) throw new Error("bla");} /+
     ^^^^ [warn]: %s +/

/++
trust nothrow before everything
+/
void bar5() nothrow {try throw new Exception("bla"); catch(Exception) assert(0);}

/++
case of throw in nested func
+/
void bar6() /+
     ^^^^ [warn]: %s +/
{
	void foo(){throw new AssertError("bla");}
	foo();
}

/++
case of throw in nested func but caught
+/
void bar7()
{
	void foo(){throw new AssertError("bla");}
	try foo();
	catch (AssertError){}
}

/++
case of double throw in nested func but only 1 caught
+/
void bar8() /+
     ^^^^ [warn]: %s +/
{
	void foo(){throw new AssertError("bla");throw new Error("bla");}
	try foo();
	catch (Error){}
}}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_THROW_MESSAGE.format("object.Exception"),
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_THROW_MESSAGE.format("object.Error"),
		format((ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_THROW_MESSAGE,
			"properly_documented_public_functions.AssertError"),
		format((ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_THROW_MESSAGE,
			"properly_documented_public_functions.AssertError")
	), sac, AnalysisPhase.semantic);
}

unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
private
{
	/++
	private block
	+/
	void hidden(){throw new Exception("bla");}
}

/++
private attribute
+/
private void hiddenToo(){throw new Exception("bla");}

/++
no semantic analysis
+/
void bar(){throw new Exception("bla");} /+
     ^^^ [warn]: %s +/
}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_THROW_MESSAGE.format("Exception")
	), sac);

	assertAnalyzerWarnings(q{
/++
private attribute
+/
private template Hidden(Bar){}

private:
/++
explicitly public in a private block
+/
public template Shown(Baz){} /+
                      ^^^ [warn]: %s +/
}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("Baz")
	), sac);

	assertAnalyzerWarnings(q{
/++
no semantic analysis
+/
template Foo(Bar){} /+
             ^^^ [warn]: %s +/
}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_TEMPLATE_PARAMS_MESSAGE.format("Bar")
	), sac);
}

unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
/**
 * Params:
 *  name = The name.
 * Returns: true
 */
bool stars(string name)
{
    return true;
}

/++
 + Params:
 +  name = The name.
 + Returns: true
 +/
bool pluses(string name)
{
    return true;
}

/**
 * Returns: The value.
 */
int value()
{
    return 1;
}
}c, sac);
}

unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
/// Gets it.
@property get() { return 1; } /+
          ^^^ [warn]: %s +/
}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_RETURNS_MESSAGE
	), sac);

	assertAnalyzerWarnings(q{
/// Does it.
void unnamed(T)(T)
{
}

/**
 * Params:
 *  value = the value
 */
void partlyNamed(T)(T value, int)
{
}
}c, sac);
}

unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
/++
enforce
+/
void bar() /+
     ^^^ [warn]: %s +/
{
    enforce(condition);
}

/++
enforce
+/
void baz() /+
     ^^^ [warn]: %s +/
{
    enforce!AssertError(condition);
}

/++
enforce
+/
void qux() /+
     ^^^ [warn]: %s +/
{
    enforce!(AssertError)(condition);
}

/++
enforce
+/
void foo() /+
     ^^^ [warn]: %s +/
{
    void bar()
    {
        enforce!AssertError(condition);
    }
    bar();
}

/++
enforce

Throws: Exception if...
+/
void documented()
{
    enforce(condition);
}
}c.format(
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_THROW_MESSAGE.format("Exception"),
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_THROW_MESSAGE.format("AssertError"),
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_THROW_MESSAGE.format("AssertError"),
		(ProperlyDocumentedPublicFunctions!ASTCodegen).MISSING_THROW_MESSAGE.format("AssertError")
	), sac);
}

// https://github.com/dlang-community/D-Scanner/issues/583
unittest
{
	StaticAnalysisConfig sac = disabledConfig;
	sac.properly_documented_public_functions = Check.enabled;

	assertAnalyzerWarnings(q{
	/++
	Implements the homonym function (also known as `accumulate`)
	Returns:
		the accumulated `result`
	Params:
		fun = one or more functions
	+/
	template reduce(fun...)
	if (fun.length >= 1)
	{
		/++
		No-seed version. The first element of `r` is used as the seed's value.
		Params:
			r = an iterable value as defined by `isIterable`
		Returns:
			the final result of the accumulator applied to the iterable
		+/
		auto reduce(R)(R r){}
	}
	}c.format(
	), sac, AnalysisPhase.semantic);

	stderr.writeln("Unittest for ProperlyDocumentedPublicFunctions passed.");
}
