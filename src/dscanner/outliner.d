//          Copyright Brian Schott (Hackerpilot) 2012.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.outliner;

import dparse.lexer;
import dparse.ast;
import dparse.formatter;
import std.stdio;
import std.string;
import std.array;
import std.conv;

/// Prints declarations as an indented outline with source line numbers.
final class Outliner : ASTVisitor
{
	alias visit = ASTVisitor.visit;

	/// Sends the declaration outline to the supplied stream.
	this(File output)
	{
		writer.output = output;
	}

	override void visit(const ClassDeclaration classDec)
	{
		writer.printIndentation();
		writer.output.writeln("class ", classDec.name.text, " : ", classDec.name.line);
		writer.indent();
		classDec.accept(this);
		writer.outdent();
		writer.finish();
	}

	override void visit(const EnumDeclaration enumDec)
	{
		writer.printIndentation();
		writer.output.writeln("enum ", enumDec.name.text, " : ", enumDec.name.line);
		writer.indent();
		enumDec.accept(this);
		writer.outdent();
		writer.finish();
	}

	override void visit(const AnonymousEnumMember enumMem)
	{
		writer.printIndentation();

		writer.output.write("enum ");

		if (auto memberType = enumMem.type)
		{
			auto app = appender!(char[])();
			auto formatter = new Formatter!(typeof(app))(app);
			formatter.format(memberType);
			writer.output.write(app.data, " ");
		}

		writer.output.writeln(enumMem.name.text, " : ", enumMem.name.line);
		writer.finish();
	}

	override void visit(const EnumMember enumMem)
	{
		writer.printIndentation();
		writer.output.writeln(enumMem.name.text, " : ", enumMem.name.line);
		writer.finish();
	}

	override void visit(const FunctionDeclaration functionDec)
	{
		writer.printIndentation();

		writer.writeFunctionModifiers(functionDec);

		auto app = appender!(char[])();
		auto f = new Formatter!(typeof(app))(app);

		if (auto returnType = functionDec.returnType)
		{
			f.format(returnType);
		}

		const name = functionDec.name;
		app.put(" " ~ name.text);
		f.format(functionDec.parameters);
		writer.output.writeln(app.data, " : ", name.line);
		writer.finish();
	}

	override void visit(const InterfaceDeclaration interfaceDec)
	{
		writer.printIndentation();
		writer.output.writeln("interface ", interfaceDec.name.text, " : ", interfaceDec.name.line);
		writer.indent();
		interfaceDec.accept(this);
		writer.outdent();
		writer.finish();
	}

	override void visit(const StructDeclaration structDec)
	{
		writer.printIndentation();
		writer.output.writeln("struct ", structDec.name.text, " : ", structDec.name.line);
		writer.indent();
		structDec.accept(this);
		writer.outdent();
		writer.finish();
	}

	override void visit(const TemplateDeclaration templateDeclaration)
	{
		writer.printIndentation();
		writer.output.writeln("template ", templateDeclaration.name.text, " : ",
				templateDeclaration.name.line);
		writer.indent();
		templateDeclaration.accept(this);
		writer.outdent();
		writer.finish();
	}

	//dfmt off
	override void visit(const StaticConstructor s) {}

	override void visit(const StaticDestructor s) {}

	override void visit(const SharedStaticConstructor s) {}

	override void visit(const SharedStaticDestructor s) {}

	override void visit(const Constructor c) {}

	override void visit(const Unittest u) {}

	// dfmt on

	override void visit(const UnionDeclaration unionDeclaration)
	{
		writer.printIndentation();
		writer.output.writeln("union ", unionDeclaration.name.text, " : ", unionDeclaration.name.line);
		writer.indent();
		unionDeclaration.accept(this);
		writer.outdent();
		writer.finish();
	}

	override void visit(const VariableDeclaration variableDeclaration)
	{
		foreach (const Declarator d; variableDeclaration.declarators)
		{
			writer.printIndentation();
			auto app = appender!(char[])();

			if (variableDeclaration.type !is null)
			{
				auto f = new Formatter!(typeof(app))(app);
				f.format(variableDeclaration.type);
			}

			writer.output.writeln(app.data, " ", d.name.text, " : ", d.name.line);
		}

		writer.finish();
	}

	private static struct OutlineWriter
	{
		int indentLevel;
		File output;

		void writeFunctionModifiers(const FunctionDeclaration declaration)
		{
			if (declaration.hasAuto)
			{
				output.write("auto ");
			}

			if (declaration.hasRef)
			{
				output.write("ref ");
			}
		}

		void finish()
		{
			if (indentLevel != 0)
			{
				return;
			}

			output.writeln();
		}

		void printIndentation()
		{
			foreach (i; 0 .. indentLevel)
			{
				output.write("    ");
			}
		}

		void indent()
		{
			indentLevel++;
		}

		void outdent()
		{
			indentLevel--;
		}
	}

	/// Tracks indentation while emitting the outline.
	OutlineWriter writer;
}
