//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.symbol_finder;

import std.stdio : File;
import dparse.lexer;
import dparse.parser;
import dscanner.utils : TagParser;
import dparse.ast;
import dparse.rollback_allocator;
import std.stdio;
import std.file : isFile;

/// Prints declarations matching a symbol in the selected files.
void findDeclarationOf(File output, string symbolName, string[] fileNames)
{
	findDeclarationOf((string fileName, size_t line, size_t column)
	{
		output.writefln("%s(%d:%d)", fileName, line, column);
	}, symbolName, fileNames);
}

/// Delegate that gets called every time a declaration gets found
alias OutputHandler = void delegate(string fileName, size_t line, size_t column);

/// Calls `output` for each matching declaration in `fileNames`, where `stdin` designates standard input.
void findDeclarationOf(scope OutputHandler output, string symbolName, string[] fileNames)
{
	auto parser = TagParser(StringCache(StringCache.defaultBucketCount));
	auto visitor = new FinderVisitor(output, symbolName);

	foreach (fileName; fileNames)
	{
		File f = fileName == "stdin" ? std.stdio.stdin : File(fileName);
		assert(fileName == "stdin" || isFile(fileName));

		parser.visitFile(fileName, f, (Module m, ubyte[])
		{
			visitor.fileName = fileName;
			visitor.visit(m);
		});
	}
}

private:

final class FinderVisitor : ASTVisitor
{
	this(OutputHandler output, string symbolName)
	{
		this.output = output;
		this.symbolName = symbolName;
	}

	mixin generateVisit!FunctionDeclaration;
	mixin generateVisit!ClassDeclaration;
	mixin generateVisit!InterfaceDeclaration;
	mixin generateVisit!StructDeclaration;
	mixin generateVisit!UnionDeclaration;
	mixin generateVisit!TemplateDeclaration;

	override void visit(const EnumDeclaration dec)
	{
		if (dec.name.text != symbolName)
		{
			return;
		}

		output(fileName, dec.name.line, dec.name.column);
	}

	override void visit(const AnonymousEnumMember member)
	{
		if (member.name.text != symbolName)
		{
			return;
		}

		output(fileName, member.name.line, member.name.column);
	}

	override void visit(const EnumMember member)
	{
		if (member.name.text != symbolName)
		{
			return;
		}

		output(fileName, member.name.line, member.name.column);
	}

	override void visit(const AliasDeclaration dec)
	{
		auto names = dec.declaratorIdentifierList;

		foreach (ident; names is null ? null : names.identifiers)
		{
			if (ident.text == symbolName)
			{
				output(fileName, ident.line, ident.column);
			}
		}

		foreach (initializer; dec.initializers)
		{
			if (initializer.name.text == symbolName)
			{
				output(fileName, initializer.name.line,
						initializer.name.column);
			}
		}
	}

	override void visit(const Declarator dec)
	{
		if (dec.name.text != symbolName)
		{
			return;
		}

		output(fileName, dec.name.line, dec.name.column);
	}

	override void visit(const AutoDeclaration ad)
	{
		foreach (part; ad.parts)
		{
			if (part.identifier.text == symbolName)
			{
				output(fileName, part.identifier.line, part.identifier.column);
			}
		}
	}

	override void visit(const FunctionBody)
	{
	}

	mixin template generateVisit(T)
	{
		override void visit(const T t)
		{
			if (t.name.text == symbolName)
			{
				output(fileName, t.name.line, t.name.column);
			}

			t.accept(this);
		}
	}

	alias visit = ASTVisitor.visit;

	OutputHandler output;
	string symbolName;
	string fileName;
}
