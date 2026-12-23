//          Copyright Brian Schott (Hackerpilot) 2012.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.ctags;

import dparse.parser;
import dscanner.utils : TagParser, readSizedFile;
import dparse.lexer;
import dparse.ast;
import dparse.rollback_allocator;
import std.algorithm;
import std.range;
import std.stdio;
import std.array;
import std.conv;
import std.typecons;
import containers.ttree;
import std.string;

/// Writes Exuberant Ctags entries for `fileNames` to `output`.
void printCtags(File output, string[] fileNames)
{
	TTree!string tags;
	auto parser = TagParser(StringCache(StringCache.defaultBucketCount));

	foreach (fileName; fileNames)
	{
		auto bytes = fileName == "stdin" ? readTagInput() : readSizedFile(File(fileName));

		if (!bytes.length && fileName != "stdin")
		{
			continue;
		}

		RollbackAllocator rba;
		auto m = parser.parse(bytes, fileName, rba);

		auto printer = new CTagsPrinter(&tags);
		printer.fileName = fileName;
		printer.visit(m);
	}

	output.write("!_TAG_FILE_FORMAT\t2\n" ~ "!_TAG_FILE_SORTED\t1\n" ~ "!_TAG_FILE_AUTHOR\tBrian Schott\n"
			~ "!_TAG_PROGRAM_URL\thttps://github.com/dlang-community/D-Scanner/\n");
	tags[].copy(output.lockingTextWriter);
}

private ubyte[] readTagInput()
{
	File f = std.stdio.stdin;
	immutable stepSize = 4096;
	ubyte[] buffer = uninitializedArray!(ubyte[])(stepSize);

	while (true)
	{
		auto dataRead = f.rawRead(buffer[$ - stepSize .. $]);

		if (dataRead.length < stepSize)
		{
			return buffer[0 .. $ - (stepSize - dataRead.length)];
		}

		buffer.length += stepSize;
	}
}

private:

/// Controls whether an access modifier survives the return from an AST node.
enum AccessState
{
	Reset, /// when ascending the AST reset back to the previous access.
	Keep /// when ascending the AST keep the new access.
}

alias ContextType = Tuple!(string, "c", string, "access");

final class CTagsPrinter : ASTVisitor
{
	public this(TTree!string* output)
	{
		this.tagLines = output;
	}

	override void visit(const ClassDeclaration dec)
	{
		tagLines.insert("%s\t%s\t%d;\"\tc\tline:%d%s%s\n".format(dec.name.text,
				fileName, dec.name.line, dec.name.line, context.c, context.access));
		immutable c = context;
		context = ContextType("\tclass:" ~ dec.name.text, "\taccess:public");
		dec.accept(this);
		context = c;
	}

	override void visit(const StructDeclaration dec)
	{
		if (dec.name == tok!"")
		{
			dec.accept(this);
			return;
		}

		tagLines.insert("%s\t%s\t%d;\"\ts\tline:%d%s%s\n".format(dec.name.text,
				fileName, dec.name.line, dec.name.line, context.c, context.access));
		immutable c = context;
		context = ContextType("\tstruct:" ~ dec.name.text, "\taccess:public");
		dec.accept(this);
		context = c;
	}

	override void visit(const InterfaceDeclaration dec)
	{
		tagLines.insert("%s\t%s\t%d;\"\ti\tline:%d%s%s\n".format(dec.name.text,
				fileName, dec.name.line, dec.name.line, context.c, context.access));
		immutable c = context;
		context = ContextType("\tinterface:" ~ dec.name.text, context.access);
		dec.accept(this);
		context = c;
	}

	override void visit(const TemplateDeclaration dec)
	{
		auto params = CTagsPrinter.paramsToString(dec);

		tagLines.insert("%s\t%s\t%d;\"\tT\tline:%d%s%s\tsignature:%s\n".format(dec.name.text,
				fileName, dec.name.line, dec.name.line, context.c, context.access, params));
		immutable c = context;
		context = ContextType("\ttemplate:" ~ dec.name.text, context.access);
		dec.accept(this);
		context = c;
	}

	override void visit(const FunctionDeclaration dec)
	{
		auto params = CTagsPrinter.paramsToString(dec);

		tagLines.insert("%s\t%s\t%d;\"\tf\tline:%d%s%s\tsignature:%s\n".format(dec.name.text,
				fileName, dec.name.line, dec.name.line, context.c, context.access, params));
	}

	override void visit(const Constructor dec)
	{
		auto params = CTagsPrinter.paramsToString(dec);

		tagLines.insert("this\t%s\t%d;\"\tf\tline:%d%s\tsignature:%s%s\n".format(fileName,
				dec.line, dec.line, context.c, params, context.access));
	}

	override void visit(const Destructor dec)
	{
		tagLines.insert("~this\t%s\t%d;\"\tf\tline:%d%s\n".format(fileName,
				dec.line, dec.line, context.c));
	}

	override void visit(const EnumDeclaration dec)
	{
		tagLines.insert("%s\t%s\t%d;\"\tg\tline:%d%s%s\n".format(dec.name.text,
				fileName, dec.name.line, dec.name.line, context.c, context.access));
		immutable c = context;
		context = ContextType("\tenum:" ~ dec.name.text, context.access);
		dec.accept(this);
		context = c;
	}

	override void visit(const UnionDeclaration dec)
	{
		if (dec.name == tok!"")
		{
			dec.accept(this);
			return;
		}

		tagLines.insert("%s\t%s\t%d;\"\tu\tline:%d%s\n".format(dec.name.text,
				fileName, dec.name.line, dec.name.line, context.c));
		immutable c = context;
		context = ContextType("\tunion:" ~ dec.name.text, context.access);
		dec.accept(this);
		context = c;
	}

	override void visit(const AnonymousEnumMember mem)
	{
		tagLines.insert("%s\t%s\t%d;\"\te\tline:%d%s\n".format(mem.name.text,
				fileName, mem.name.line, mem.name.line, context.c));
	}

	override void visit(const EnumMember mem)
	{
		tagLines.insert("%s\t%s\t%d;\"\te\tline:%d%s\n".format(mem.name.text,
				fileName, mem.name.line, mem.name.line, context.c));
	}

	override void visit(const VariableDeclaration dec)
	{
		foreach (d; dec.declarators)
		{
			tagLines.insert("%s\t%s\t%d;\"\tv\tline:%d%s%s\n".format(d.name.text,
					fileName, d.name.line, d.name.line, context.c, context.access));
		}

		dec.accept(this);
	}

	override void visit(const AutoDeclaration dec)
	{
		foreach (part; dec.parts)
		{
			const i = part.identifier;
			tagLines.insert("%s\t%s\t%d;\"\tv\tline:%d%s%s\n".format(i.text,
					fileName, i.line, i.line, context.c, context.access));
		}

		dec.accept(this);
	}

	override void visit(const Invariant dec)
	{
		tagLines.insert("invariant\t%s\t%d;\"\tv\tline:%d%s%s\n".format(fileName,
				dec.line, dec.line, context.c, context.access));
	}

	override void visit(const ModuleDeclaration dec)
	{
		context = ContextType("", "\taccess:public");
		dec.accept(this);
	}

	override void visit(const Attribute attribute)
	{
		static immutable string[IdType] accessByAttribute = [
			tok!"export": "\taccess:public",
			tok!"public": "\taccess:public",
			tok!"package": "\taccess:protected",
			tok!"protected": "\taccess:protected",
			tok!"private": "\taccess:private"
		];
		context.access = accessByAttribute.get(attribute.attribute.type, context.access);
		attribute.accept(this);
	}

	override void visit(const AttributeDeclaration dec)
	{
		accessSt = AccessState.Keep;
		dec.accept(this);
	}

	override void visit(const Declaration dec)
	{
		immutable c = context;
		dec.accept(this);

		final switch (accessSt) with (AccessState)
		{
		case Reset:
			context = c;
			break;
		case Keep:
			break;
		}

		accessSt = AccessState.Reset;
	}

	override void visit(const Unittest dec)
	{
		// Omit declarations local to a unittest from the tags file.
	}

	override void visit(const AliasDeclaration dec)
	{
		// Old style alias
		if (dec.declaratorIdentifierList)
		{
			foreach (i; dec.declaratorIdentifierList.identifiers)
			{
				tagLines.insert("%s\t%s\t%d;\"\ta\tline:%d%s%s\n".format(i.text,
						fileName, i.line, i.line, context.c, context.access));
			}
		}

		dec.accept(this);
	}

	override void visit(const AliasInitializer dec)
	{
		tagLines.insert("%s\t%s\t%d;\"\ta\tline:%d%s%s\n".format(dec.name.text,
				fileName, dec.name.line, dec.name.line, context.c, context.access));

		dec.accept(this);
	}

	override void visit(const AliasThisDeclaration dec)
	{
		auto name = dec.identifier;
		tagLines.insert("%s\t%s\t%d;\"\ta\tline:%d%s%s\n".format(name.text,
				fileName, name.line, name.line, context.c, context.access));

		dec.accept(this);
	}

	alias visit = ASTVisitor.visit;
	string fileName;
	TTree!string* tagLines;
	ContextType context;
	AccessState accessSt;

	static string paramsToString(Dec)(const Dec dec)
	{
		import dparse.formatter : Formatter;

		auto app = appender!string();
		auto formatter = new Formatter!(typeof(app))(app);

		static if (is(Dec == FunctionDeclaration) || is(Dec == Constructor))
		{
			formatter.format(dec.parameters);
		}
		else static if (is(Dec == TemplateDeclaration))
		{
			formatter.format(dec.templateParameters);
		}

		return app.data;
	}
}
