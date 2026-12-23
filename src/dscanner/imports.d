//          Copyright Brian Schott (Hackerpilot) 2012.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.imports;

import std.stdio;
import std.container.rbtree;
import dscanner.utils;
import dmd.visitor.permissive;
import dmd.visitor.transitive;
import dmd.tokens;
import dmd.common.outbuffer;
import core.stdc.stdio;
import dmd.parse;
import dmd.astbase;
import dmd.id;
import dmd.globals;
import dmd.identifier;
import core.memory;
import std.stdio;
import std.file;
import std.conv : to;

/// Selects how far to follow imports.
enum ImportTraversal
{
	/// List imports in the input files.
	direct,
	/// Also follow imports in discovered modules.
	recursive
}

/// Collects the qualified names of imported modules.
extern(C++) final class ImportVisitor(AST) : ParseTimeTransitiveVisitor!AST
{
    alias visit = ParseTimeTransitiveVisitor!AST.visit;

	this()
	{
		imports = new RedBlackTree!string;
	}

    override void visit(AST.Import imp)
    {
		import std.conv : to;
		string s;

        foreach (const pid; imp.packages)
        {
            s = s ~ to!string(pid.toChars()) ~ ".";
        }

		s ~= to!string(imp.id.toChars());
		imports.insert(s);
    }

	RedBlackTree!string imports;
}

/// Writes the modules imported by the input files.
void printImports(InputSource inputSource, string[] args, string[] importPaths, ImportTraversal traversal)
{
	import std.path : buildPath, dirSeparator;
	import std.file : isFile, exists;
	import std.array : replace, empty;
	import std.range : chain;

	auto importedFiles = new RedBlackTree!(string);

	const fileNames = inputSource == InputSource.standardInput ? ["stdin"] : expandArgs(args);

	foreach (name; fileNames)
	{
		visitFile(inputSource, name, importedFiles);
	}

	if (importPaths.empty)
	{
		foreach (item; importedFiles[])
		{
			writeln(item);
		}

		return;
	}

	string resolveImport(string item)
	{
		string moduleAt(string base)
		{
			foreach (candidate; [base ~ ".d", base ~ ".di", buildPath(base, "package.d"),
				buildPath(base, "package.di")])
			{
				if (exists(candidate) && isFile(candidate))
				{
					return candidate;
				}
			}

			return null;
		}

		const relative = item.replace(".", dirSeparator);

		foreach (path; importPaths)
		{
			const base = buildPath(path, relative);
			auto resolved = moduleAt(base);

			if (resolved.length)
			{
				return resolved;
			}
		}

		return null;
	}

	auto resolvedModules = new RedBlackTree!(string);
	auto resolvedLocations = new RedBlackTree!(string);
	auto discoverImports()
	{
		auto discovered = new RedBlackTree!string;

		foreach (item; importedFiles[])
		{
			const path = resolveImport(item);

			if (path is null)
			{
				writeln("Could not resolve location of ", item);
				continue;
			}

			resolvedModules.insert(item);
			resolvedLocations.insert(path);

			if (traversal == ImportTraversal.recursive)
			{
				visitFile(InputSource.file, path, discovered);
			}
		}

		foreach (known; chain(importedFiles[], resolvedModules[]))
		{
			discovered.removeKey(known);
		}

		return discovered;
	}

	while (!importedFiles.empty)
	{
		importedFiles = discoverImports();
	}

	foreach (resolved; resolvedLocations[])
	{
		writeln(resolved);
	}
}

private void visitFile(InputSource inputSource, string fileName, RedBlackTree!string importedModules)
{
	import dmd.errorsink : ErrorSinkNull;

	Id.initialize();
	global._init();
	global.params.useUnitTests = true;
	ASTBase.Type._init();

	import std.string : toStringz;

	const bytes = inputSource == InputSource.standardInput ? readStdin() : readFile(fileName);
	// the lexer stops at a terminating zero, so without one it reads past the buffer
	auto input = cast(char[]) bytes ~ '\0';

	auto id = Identifier.idPool(fileName);
	auto m = new ASTBase.Module(fileName.toStringz, id, doDocComment: false, doHdrGen: false);
	scope p = new Parser!ASTBase(m, input, doDocComment: false, new ErrorSinkNull, null, doUnittests: false);
	p.nextToken();
	m.members = p.parseModule();

	scope vis = new ImportVisitor!ASTBase();
	m.accept(vis);
	importedModules.insert(vis.imports[]);
}

unittest
{
	import std.stdio : File;
	import dscanner.analysis.helpers : removeTestFile;

	auto deleteme = "test.txt";
	File file = File(deleteme, "w");
	scope (exit) removeTestFile(deleteme);

	file.write(q{
		import std.stdio;
		import std.fish : scales, head;
		import DAGRON = std.experimental.dragon;
		import std.file;
	});

	file.close();

	auto importedFiles = new RedBlackTree!(string);
	visitFile(InputSource.file, deleteme, importedFiles);

	auto expected = new RedBlackTree!(string);
	expected.insert("std.stdio");
	expected.insert("std.fish");
	expected.insert("std.file");
	expected.insert("std.experimental.dragon");

	assert(expected == importedFiles);
}
