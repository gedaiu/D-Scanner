module dscanner.analysis.base;

import dparse.ast;
import dscanner.analysis.source_range : SourcePositions;
import std.array;
import std.container;
import std.string;
import std.sumtype;
import dmd.attrib : UserAttributeDeclaration;
import dmd.dsymbol : Dsymbol;
import dmd.visitor.transitive;
import dmd.visitor;
import dmd.func;
import core.stdc.string;

/// Identifies the construct preceding an opening brace.
enum BraceContext
{
	/// Apply the statement brace style.
	statement,
	/// Apply the function brace style.
	functionDeclaration
}

/// Identifies the severity of a reported diagnostic.
enum DiagnosticKind
{
	/// Report a lint finding.
	warning,
	/// Report an error.
	error
}

/// Selects the analysis phase for a diagnostic check.
enum AnalysisPhase
{
	/// Analyze the parsed module.
	syntax,
	/// Run semantic analysis before collecting warnings.
	semantic
}

/// Controls whether an analyzer visits unittest code.
enum TestCode
{
	/// Visit declarations inside unittests.
	analyse,
	/// Leave unittest bodies out of the analysis.
	skip
}

///
struct AutoFix
{
	///
	struct CodeReplacement
	{
		/// Half-open byte range to replace. Equal offsets indicate an insertion.
		size_t[2] range;

		/// The new text to put inside the range. (empty to delete text)
		string newText;
	}

	/// Analyzer-specific context for resolving replacements on demand.
	struct ResolveContext
	{
		/// Numeric arguments interpreted by the analyzer.
		ulong[3] params;

		/// For dynamically sized data, may contain binary data.
		string extraInfo;
	}

	/// Display name for the UI.
	string name;

	/// Sorted, disjoint edits to apply in reverse order, or context to resolve using the message key.
	SumType!(CodeReplacement[], ResolveContext) replacements;

	invariant
	{
		replacements.match!(
			(const CodeReplacement[] replacement)
			{
				import std.algorithm : isSorted;

				foreach (change; replacement)
				{
					assert(change.range[0] <= change.range[1]);
				}

				assert(replacement.isSorted!"a.range[0] < b.range[0]");
			},
			(_) {}
		);
	}

	/// Records the context needed to compute an edit on demand.
	static AutoFix resolveLater(string name, ulong[3] params, string extraInfo = null)
	{
		AutoFix ret;
		ret.name = name;
		ret.replacements = ResolveContext(params, extraInfo);
		return ret;
	}

	/// Replaces the bytes between two source offsets.
	static AutoFix replacement(size_t tokenStart, size_t tokenEnd, string newText, string name)
	{
		AutoFix ret;
		ret.name = name;
		ret.replacements = [
			AutoFix.CodeReplacement([tokenStart, tokenEnd], newText)
		];
		return ret;
	}

	/// Replaces a half-open source range.
	static AutoFix replacement(size_t[2] range, string newText, string name)
	{
		AutoFix ret;
		ret.name = name;
		ret.replacements = [
			AutoFix.CodeReplacement(range, newText)
		];
		return ret;
	}

	/// Inserts text without consuming source bytes.
	static AutoFix insertionAt(size_t index, string content, string name = null)
	{
		assert(content.length > 0, "generated auto fix inserting text without content");
		AutoFix ret;
		ret.name = name.length
			? name
			: content.strip.length
				? "Insert `" ~ content.strip ~ "`"
				: "Insert whitespace";
		ret.replacements = [
			AutoFix.CodeReplacement([index, index], content)
		];
		return ret;
	}

	/// Combines the edits from two fixes into one suggestion.
	AutoFix concat(AutoFix other) const
	{
		import std.algorithm : sort;

		static immutable string errorMsg = "Cannot concatenate code replacement with late-resolve";

		AutoFix ret;
		ret.name = name;
		CodeReplacement[] concatenated = expectReplacements(errorMsg).dup
			~ other.expectReplacements(errorMsg);
		concatenated.sort!"a.range[0] < b.range[0]";
		ret.replacements = concatenated;
		return ret;
	}

	/// Returns the concrete edits or fails if the fix still needs resolution.
	CodeReplacement[] expectReplacements(
		string errorMsg = "Expected available code replacements, not something to resolve later"
	) @safe pure nothrow @nogc
	{
		return replacements.match!(
			(replacement)
			{
				if (false)
				{
					return CodeReplacement[].init;
				}

				static if (is(immutable typeof(replacement) == immutable CodeReplacement[]))
					return replacement;
				else
					assert(false, errorMsg);
			}
		);
	}

	/// Returns the concrete edits of a read-only fix.
	const(CodeReplacement[]) expectReplacements(
		string errorMsg = "Expected available code replacements, not something to resolve later"
	) const @safe pure nothrow @nogc
	{
		return replacements.match!(
			(const replacement)
			{
				if (false)
				{
					return CodeReplacement[].init;
				}

				static if (is(immutable typeof(replacement) == immutable CodeReplacement[]))
					return replacement;
				else
					assert(false, errorMsg);
			}
		);
	}
}

/// Formatting style for autofix generation (only available for resolve autofix)
struct AutoFixFormatting
{
	/// Sentinel used when no formatting settings are available.
	enum AutoFixFormatting invalid = AutoFixFormatting(BraceStyle.invalid, null, 0, null);

	/// Placement of opening braces in generated edits.
	enum BraceStyle
	{
		/// invalid, shouldn't appear in usable configs
		invalid,
		/// $(LINK https://en.wikipedia.org/wiki/Indent_style#Allman_style)
		allman,
		/// $(LINK https://en.wikipedia.org/wiki/Indent_style#Variant:_1TBS)
		otbs,
		/// $(LINK https://en.wikipedia.org/wiki/Indent_style#Variant:_Stroustrup)
		stroustrup,
		/// $(LINK https://en.wikipedia.org/wiki/Indentation_style#K&R_style)
		knr,
	}

	/// Brace style config
	BraceStyle braceStyle = BraceStyle.allman;

	/// String to insert on indentations
	string indentation = "\t";

	/// For calculating indentation size
	uint indentationWidth = 4;

	/// String to insert on line endings
	string eol = "\n";

	invariant
	{
		import std.string : strip;

		assert(indentation == "\t" || indentation.strip(" ").length == 0);
	}

	string getWhitespaceBeforeOpeningBrace(string lastLineIndent, BraceContext context) pure nothrow @safe const
	{
		final switch (braceStyle)
		{
		case BraceStyle.invalid:
			assert(false, "invalid formatter config");
		case BraceStyle.knr:
			if (context == BraceContext.functionDeclaration)
			{
				goto case BraceStyle.allman;
			}

			goto case BraceStyle.otbs;
		case BraceStyle.otbs:
		case BraceStyle.stroustrup:
			return " ";
		case BraceStyle.allman:
			return eol ~ lastLineIndent;
		}
	}
}

/// A diagnostic with source ranges, a description and optional fixes.
struct Message
{
	/// The primary source range or a related location that helps explain the issue.
	struct Diagnostic
	{
		/// Name of the file where the warning was triggered.
		string fileName;

		/// Byte index from start of file the warning was triggered.
		size_t startIndex, endIndex;

		/// Line number where the warning was triggered, 1-based.
		size_t startLine, endLine;

		/// Column number where the warning was triggered. (in bytes)
		size_t startColumn, endColumn;

		/// Warning message, may be null for supplemental diagnostics.
		string message;

		deprecated("Use startLine instead") alias line = startLine;
		deprecated("Use startColumn instead") alias column = startColumn;

		/// Builds a diagnostic spanning columns on one line.
		static Diagnostic from(string fileName, size_t[2] index, size_t line, size_t[2] columns, string message)
		{
			return Message.Diagnostic(fileName, index[0], index[1], line, line, columns[0], columns[1], message);
		}

		/// Builds a diagnostic from offsets and their mapped source positions.
		static Diagnostic from(string fileName, size_t[2] index, SourcePositions positions, string message)
		{
			return Message.Diagnostic(fileName, index[0], index[1], positions.lines[0],
				positions.lines[1], positions.columns[0], positions.columns[1], message);
		}
	}

	/// Primary warning
	Diagnostic diagnostic;

	/// List of supplemental warnings / hint locations
	Diagnostic[] supplemental;

	/// Name of the warning
	string key;

	/// Check name
	string checkName;

	/// Suggested edits or context for resolving them on demand.
	AutoFix[] autofixes;

	/// Creates a message at a single source position.
	this(string fileName, size_t line, size_t column, string key = null, string message = null, string checkName = null)
	{
		this(fileName, line, column, key, message, checkName, null);
	}

	/// Creates a message at a single source position.
	this(string fileName, size_t line, size_t column, string key = null, string message = null,
		string checkName = null, AutoFix[] autofixes = null)
	{
		diagnostic.fileName = fileName;
		diagnostic.startLine = diagnostic.endLine = line;
		diagnostic.startColumn = diagnostic.endColumn = column;
		diagnostic.message = message;
		this.key = key;
		this.checkName = checkName;
		this.autofixes = autofixes;
	}

	/// Associates a source diagnostic with its originating check.
	this(Diagnostic diagnostic, string key = null, string checkName = null, AutoFix[] autofixes = null)
	{
		this.diagnostic = diagnostic;
		this.key = key;
		this.checkName = checkName;
		this.autofixes = autofixes;
	}

	/// Creates a diagnostic with related locations and suggested edits.
	this(Diagnostic diagnostic, Diagnostic[] supplemental, string key = null,
		string checkName = null, AutoFix[] autofixes = null)
	{
		this.diagnostic = diagnostic;
		this.supplemental = supplemental;
		this.key = key;
		this.checkName = checkName;
		this.autofixes = autofixes;
	}

	alias diagnostic this;
}

/// Orders diagnostics by starting line and column.
enum comparitor = q{ a.startLine < b.startLine || (a.startLine == b.startLine && a.startColumn < b.startColumn) };

alias MessageSet = RedBlackTree!(Message, comparitor, true);

/// Associates a visitor with its configuration key.
mixin template AnalyzerInfo(string checkName)
{
	enum string name = checkName;

	extern (D) override protected string getName()
	{
		return name;
	}
}

/// Traverses the DMD syntax tree and collects diagnostics.
extern(C++) abstract class BaseAnalyzerDmd : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	/// Sets up the check for one source file with the requested unittest policy.
	extern(D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		this.fileName = fileName;
		this.testCode = testCode;
		_messages = new MessageSet;
	}

	/// Returns: The check name supplied by the derived visitor's `AnalyzerInfo` mixin.
	extern(D) string getName()
	{
		assert(0);
	}

	/// Returns the diagnostics collected while visiting the file.
	extern(D) Message[] messages()
	{
		return _messages[].array;
	}

	override void visit(UnitTestDeclaration ud)
	{
		if (testCode == TestCode.skip)
		{
			return;
		}

		super.visit(ud);
	}

protected:
	extern (D) void reportUnused(Scope)(Scope declarations, string key, string message)
	{
		import std.format : format;

		foreach (declaration; declarations.byValue)
		{
			if (declaration.isUsed)
			{
				continue;
			}

			addErrorMessage(declaration.range, key, message.format(declaration.name));
		}
	}

	extern (D) void addErrorMessage(size_t line, size_t column, string key, string message)
	{
		_messages.insert(Message(fileName, line, column, key, message, getName()));
	}

	extern (D) void addErrorMessage(size_t line, size_t column, string key, string message, AutoFix[] autofixes)
	{
		_messages.insert(Message(fileName, line, column, key, message, getName(), autofixes));
	}

	extern (D) void addErrorMessage(Message.Diagnostic diagnostic, string key, AutoFix[] autofixes = null)
	{
		_messages.insert(Message(diagnostic, key, getName(), autofixes));
	}

	/// Reports a diagnostic covering the source bytes `[offsets[0], offsets[1])`.
	extern (D) void addErrorMessage(size_t[2] offsets, string key, string message, AutoFix[] autofixes = null)
	{
		_messages.insert(Message(diagnosticAt(offsets, message), key, getName(), autofixes));
	}

	/// ditto, with `supplemental` diagnostics pointing at related code.
	extern (D) void addErrorMessage(size_t[2] offsets, string key, string message,
		Message.Diagnostic[] supplemental)
	{
		_messages.insert(Message(diagnosticAt(offsets, message), supplemental, key, getName()));
	}

	/// A diagnostic covering the source bytes `[offsets[0], offsets[1])`.
	extern (D) Message.Diagnostic diagnosticAt(size_t[2] offsets, string message)
	{
		import dscanner.analysis.source_range : positionsOf;

		const positions = positionsOf(source, offsets);
		return Message.Diagnostic.from(fileName, offsets, positions, message);
	}

	/// Offsets of the first identifier spelled `name` at or after `offset`.
	extern (D) size_t[2] identifierRange(size_t offset, const(char)[] name)
	{
		import dscanner.analysis.source_range : findIdentifier;

		const identifier = findIdentifier(source, offset, name);
		return [identifier.start, identifier.end];
	}

	/// Offsets of the name `symbol` declares.
	extern (D) size_t[2] nameRange(Dsymbol symbol)
	{
		return identifierRange(symbol.loc.fileOffset, symbol.ident.toString());
	}

	/// The text of the analyzed file, followed by a 0 byte in memory.
	extern (D) const(char)[] source()
	{
		import dscanner.utils : readFile;

		if (_source is null)
		{
			_source = cast(const(char)[]) (readFile(fileName) ~ '\0');
		}

		return _source[0 .. $ - 1];
	}

	extern (D) const(char)[] _source;

	extern (D) TestCode testCode;

	/// Path to the source file under analysis.
	extern (D) string fileName;

	extern (D) MessageSet _messages;

	extern (D) bool shouldIgnoreDecl(UserAttributeDeclaration userAtt, string key)
	{
		import std.algorithm : startsWith;
		import std.string : indexOf;

		if (userAtt is null)
		{
			return false;
		}

		auto atts = userAtt.atts;

		if (!atts || !atts.length)
		{
			return false;
		}

		auto att = (*atts)[0].isStringExp();

		if (!att)
		{
			return false;
		}

		string attStr = cast(string) att.toStringz();
		return attStr.startsWith("nolint") && attStr.indexOf(key) > 0;
	}
}

/// Visits the range or aggregate expression of a declaration-level `static foreach`, which the base traversal skips
extern (D) void acceptStaticForeachOperands(StaticForeach, Visitor)(StaticForeach staticForeach, Visitor visitor)
{
	if (staticForeach.aggrfe)
	{
		staticForeach.aggrfe.accept(visitor);
	}

	if (staticForeach.rangefe)
	{
		staticForeach.rangefe.accept(visitor);
	}
}

/// Collects the import aliases and selective renames of one scope; nested functions keep their own.
extern (C++) final class ImportAliasCollector(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	string[] moduleAliases;
	string[string] renamedImports;

	override void visitFuncBody(AST.FuncDeclaration func)
	{
	}

	extern (D) void collectFunctionImports(AST.FuncDeclaration func)
	{
		super.visitFuncBody(func);
	}

	override void visit(AST.Import importDeclaration)
	{
		if (importDeclaration.aliasId)
		{
			moduleAliases ~= importDeclaration.aliasId.toString().idup;
		}

		foreach (index, renamed; importDeclaration.aliases[])
		{
			if (renamed)
			{
				renamedImports[renamed.toString().idup] = importDeclaration.names[index].toString().idup;
		}
			}
	}
}

/// Collects the path of every import in a module, including local and late imports
extern (C++) class ImportedModuleCollector(AST) : SemanticTimeTransitiveVisitor
{
	alias visit = SemanticTimeTransitiveVisitor.visit;

	string[][] modules;

	override void visit(AST.StaticForeachDeclaration declaration)
	{
		super.visit(declaration);
		acceptStaticForeachOperands(declaration.sfe, this);
	}

	override void visit(AST.Import imported)
	{
		string[] path;

		path.reserve(imported.packages.length + 1);

		foreach (package_; imported.packages)
		{
			path ~= package_.toString().idup;
		}

		modules ~= path ~ imported.id.toString().idup;
	}
}

/// Imports of one scope, leaving out those local to the functions and blocks nested in it
extern (C++) package final class ScopeImportCollector(AST) : ImportedModuleCollector!AST
{
	alias visit = ImportedModuleCollector!AST.visit;

	override void visit(AST.FuncDeclaration) {}

	override void visit(AST.ScopeStatement) {}

	override void visit(AST.TemplateDeclaration declaration)
	{
		if (isEponymousFunction(declaration))
		{
			return;
		}

		super.visit(declaration);
	}

	private static bool isEponymousFunction(AST.TemplateDeclaration declaration)
	{
		if (declaration.members is null || declaration.members.length != 1)
		{
			return false;
		}

		auto member = (*declaration.members)[0];
		return member.ident == declaration.ident && member.isFuncDeclaration() !is null;
	}
}

/// The aggregate or function wrapped by a single-member template.
package auto eponymousClassOrFunction(Template)(Template declaration)
{
	auto member = singleTemplateMember(declaration);
	const isClassOrFunction = member && (member.isAggregateDeclaration() || member.isFuncDeclaration());
	return isClassOrFunction ? member : null;
}

package bool isUnittestCondition(Conditional)(Conditional declaration)
{
	auto condition = declaration.condition ? declaration.condition.isVersionCondition() : null;
	return condition && condition.ident && condition.ident.toString() == "unittest";
}

package bool isPlaceholderName(string name)
{
	foreach (character; name)
	{
		if (character != '_')
		{
			return false;
		}
	}

	return true;
}

package string[] configuredNames(string names)
{
	import std.algorithm : splitter;
	import std.array : appender;
	import std.string : strip;

	auto result = appender!(string[])();

	foreach (entry; names.splitter(','))
	{
		auto name = entry.strip;

		if (name.length)
		{
			result.put(name);
		}
	}

	return result.data;
}

package void visitTypeArguments(alias visitName, Arguments)(Arguments arguments)
{
	import dmd.dtemplate : isType;

	if (!arguments)
	{
		return;
	}

	foreach (argument; (*arguments)[])
	{
		auto type = isType(argument);

		if (type is null)
		{
			continue;
		}

		if (auto identifier = type.isTypeIdentifier())
		{
			visitName(identifier);
		}
	}
}

package string calleeName(Expression)(Expression callee)
{
	if (auto identifier = callee.isIdentifierExp())
	{
		return identifier.ident.toString().idup;
	}

	if (auto access = callee.isDotIdExp())
	{
		return access.ident.toString().idup;
	}

	if (auto templated = callee.isDotTemplateInstanceExp())
	{
		return templated.ti.name.toString().idup;
	}

	auto scoped = callee.isScopeExp();
	auto instance = scoped ? scoped.sds.isTemplateInstance() : null;
	return instance ? instance.name.toString().idup : null;
}

package struct ImportAliases(AST)
{
	string[] modules;
	string[string] renames;

	void collect(AST.Module mod)
	{
		auto collector = new ImportAliasCollector!AST();
		mod.accept(collector);
		modules = collector.moduleAliases;
		renames = collector.renamedImports;
	}

	ImportAliases withFunction(AST.FuncDeclaration func)
	{
		auto collector = new ImportAliasCollector!AST();
		collector.collectFunctionImports(func);
		auto combined = ImportAliases(modules ~ collector.moduleAliases, renames.dup);

		foreach (written, original; collector.renamedImports)
		{
			combined.renames[written] = original;
		}

		return combined;
	}
}

package auto eponymousFunction(Declaration)(Declaration declaration)
{
	auto member = eponymousMember(declaration);
	return member ? member.isFuncDeclaration() : null;
}

package auto eponymousMember(Declaration)(Declaration declaration)
{
	auto member = singleTemplateMember(declaration);
	return member && member.ident == declaration.ident ? member : null;
}

package auto singleTemplateMember(Declaration)(Declaration declaration)
{
	return declaration.members && declaration.members.length == 1 ? (*declaration.members)[0] : null;
}
