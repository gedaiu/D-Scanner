// Emacs tags based on ctags.d with this header:
//			Copyright Brian Schott (Hackerpilot) 2012.
// Distributed under the Boost Software License, Version 1.0.
//	  (See accompanying file LICENSE_1_0.txt or copy at
//			http://www.boost.org/LICENSE_1_0.txt)

module dscanner.etags;

import dparse.parser;
import dscanner.utils : TagParser;
import dparse.lexer;
import dparse.ast;
import dparse.rollback_allocator;
import std.algorithm;
import std.range;
import std.stdio;
import std.path;
import std.array;
import std.conv;
import std.string;

// Qualify tags with the module name.
version = UseModuleContext;

// DMD 2.067 gives named aggregate members public visibility. Anonymous aggregates and templates inherit visibility.

/// Writes Emacs tags for `fileNames`, including private and package declarations according to `privateVisibility`.
void printEtags(File output, TagVisibility privateVisibility, string[] fileNames)
{
	auto parser = TagParser(StringCache(StringCache.defaultBucketCount));

	foreach (fileName; fileNames)
	{
		File f = fileName == "stdin" ? std.stdio.stdin : File(fileName);

		parser.visitFile(fileName, f, (m, bytes)
		{
			auto printer = new EtagsPrinter;
			auto writer = &printer.writer;
			printer.moduleName = EtagsPrinter.TagWriter.moduleFullName(m, fileName);

			version (UseModuleContext)
				writer.scopeContext.context = printer.moduleName ~ ".";

			writer.scopeContext.privateVisibility = privateVisibility;
			writer.bytes = bytes.sansBOM;
			printer.visit(m);

			output.writef("\f\n%s,%u\n", fileName, writer.tags.length);
			writer.tags.copy(output.lockingTextWriter);
		});
	}
}

/// Controls which declarations appear in the tags file.
enum TagVisibility
{
	/// Include the declaration in the tags file.
	exposed,
	/// Omit the declaration from the tags file.
	hidden
}

private:

ubyte[] sansBOM(ubyte[] bytes)
{
	// At least handle UTF-8 since there is some in druntime/phobos
	return (bytes.length >= 3 && bytes[0 .. 3] == [0xef, 0xbb, 0xbf])
		? bytes[3 .. $] : bytes;
}

final class EtagsPrinter : ASTVisitor
{
	override void visit(const ModuleDeclaration dec)
	{
		auto tok0 = dec.moduleName.identifiers[0];
		const was = writer.scopeContext.context;
		writer.scopeContext.context = "";
		writer.maketag(moduleName, tok0.index, tok0.line);
		writer.scopeContext.context = was;
		dec.accept(this);
	}

	override void visit(const Declaration dec)
	{
		// Update value of writer.scopeContext.visibility based on this 'dec'.
		if (dec.attributeDeclaration)
		{
			auto attr = dec.attributeDeclaration.attribute;
			writer.scopeContext.updateVisibility(attr.attribute.type);
		}

		const was = writer.scopeContext.visibility;
		scope (success) writer.scopeContext.visibility = was;

		foreach (attr; dec.attributes)
		{
			writer.scopeContext.updateVisibility(attr.attribute.type);
		}

		dec.accept(this);
	}

	override void visit(const ClassDeclaration dec)
	{
		writer.maketag(dec.name);
		// class members default to public
		writer.scopeContext.visibility = TagVisibility.exposed;
		writer.scopeContext.acceptInContext(this, dec, dec.name.text);
	}

	override void visit(const StructDeclaration dec)
	{
		visitAggregate(dec, dec.name);
	}

	override void visit(const InterfaceDeclaration dec)
	{
		writer.maketag(dec.name);
		// interface members default to public
		writer.scopeContext.visibility = TagVisibility.exposed;
		writer.scopeContext.acceptInContext(this, dec, dec.name.text);
	}

	override void visit(const TemplateDeclaration dec)
	{
		writer.maketag(dec.name);
		writer.scopeContext.acceptInContext(this, dec, dec.name.text);
	}

	override void visit(const FunctionDeclaration dec)
	{
		writer.maketag(dec.name);
		// don't tag declarations in a function like thing
		writer.scopeContext.visibility = TagVisibility.hidden;
		writer.scopeContext.acceptInContext(this, dec, dec.name.text);
	}

	override void visit(const Constructor dec)
	{
		writer.maketag("this", dec.location, dec.line);
		// don't tag declarations in a function like thing
		writer.scopeContext.visibility = TagVisibility.hidden;
		writer.scopeContext.acceptInContext(this, dec, "this");
	}

	override void visit(const Destructor dec)
	{
		writer.maketag("~this", dec.index, dec.line);
		// don't tag declarations in a function like thing
		writer.scopeContext.visibility = TagVisibility.hidden;
		writer.scopeContext.acceptInContext(this, dec, "~this");
	}

	override void visit(const EnumDeclaration dec)
	{
		writer.maketag(dec.name);
		// enum members default to public
		writer.scopeContext.visibility = TagVisibility.exposed;
		writer.scopeContext.acceptInContext(this, dec, dec.name.text);
	}

	private void visitAggregate(const ASTNode dec, Token name)
	{
		if (name == tok!"")
		{
			dec.accept(this);
			return;
		}

		writer.maketag(name);
		writer.scopeContext.visibility = TagVisibility.exposed;
		writer.scopeContext.acceptInContext(this, dec, name.text);
	}

	override void visit(const UnionDeclaration dec)
	{
		visitAggregate(dec, dec.name);
	}

	override void visit(const AnonymousEnumMember mem)
	{
		writer.maketag(mem.name);
	}

	override void visit(const EnumMember mem)
	{
		writer.maketag(mem.name);
	}

	override void visit(const Unittest dec)
	{
		const was = writer.scopeContext.inUnittest;
		writer.scopeContext.inUnittest = true;
		dec.accept(this);
		writer.scopeContext.inUnittest = was;
	}

	override void visit(const VariableDeclaration dec)
	{
		foreach (d; dec.declarators)
		{
			writer.maketag(d.name);
		}

		dec.accept(this);
	}

	override void visit(const AutoDeclaration dec)
	{
		foreach (part; dec.parts)
		{
			writer.maketag(part.identifier);
		}

		dec.accept(this);
	}

	override void visit(const AliasDeclaration dec)
	{
		// Old style alias
		if (dec.declaratorIdentifierList)
		{
			foreach (i; dec.declaratorIdentifierList.identifiers)
			{
				writer.maketag(i);
			}
		}

		dec.accept(this);
	}

	override void visit(const AliasInitializer dec)
	{
		writer.maketag(dec.name);
		dec.accept(this);
	}

	override void visit(const Invariant dec)
	{
		writer.maketag("invariant", dec.index, dec.line);
	}

private:


	alias visit = ASTVisitor.visit;

	public string moduleName;

	static struct TagContext
	{
		TagVisibility visibility = TagVisibility.exposed;
		bool inUnittest;
		string context;
		TagVisibility privateVisibility = TagVisibility.hidden;

		void updateVisibility(IdType type)
		{
			// maybe change visibility based on attribute 'type'
			switch (type)
			{
			case tok!"export":
			case tok!"public":
			case tok!"protected":
				visibility = TagVisibility.exposed;
				break;
			case tok!"package":
			case tok!"private":
				visibility = privateVisibility;
				break;
			default:
				// no change
				break;
			}
		}

		void acceptInContext(ASTVisitor visitor, const ASTNode dec, string name)
		{
			// nest context before journeying on
			const c = context;
			context ~= name ~ ".";
			dec.accept(visitor);
			context = c;
		}
	}

	extern (D) static struct TagWriter
	{
		ubyte[] bytes;
		string tags;
		TagContext scopeContext;

		void maketag(string text, size_t index, ulong line)
		{
			// skip unittests and hidden declarations
			if (scopeContext.inUnittest || scopeContext.visibility == TagVisibility.hidden)
			{
				return;
			}

			// tag is a searchable string from beginning of line
			size_t b = index;

			while (b > 0 && bytes[b - 1] != '\n')
			{
				--b;
			}

			// tag end is one char beyond tag name
			size_t e = index + text.length;

			if (e < bytes.length && bytes[e] != '\n')
			{
				++e;
			}

			auto tag = cast(char[]) bytes[b .. e];
			auto tagname = scopeContext.context.empty ? text : scopeContext.context ~ text;

			// drum roll...	 the etags tag format
			tags ~= format("%s\x7f%s\x01%u,%u\n", tag, tagname, line, b);
		}

		void maketag(Token name)
		{
			maketag(name.text, name.index, name.line);
		}

		static string moduleFullName(Module m, string fileName)
		{
			// When no module declaration, just use filename and hope its valid
			if (!m.moduleDeclaration)
			{
				return fileName.baseName.stripExtension;
			}

			// reconstruct module full name
			auto moduleName = m.moduleDeclaration.moduleName;
			string[] names = new string[moduleName.identifiers.length];

			foreach (index, identifier; moduleName.identifiers)
			{
				names[index] = identifier.text;
			}

			return names.join(".");
		}
	}

	public TagWriter writer;
}
