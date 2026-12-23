module dscanner.utils;

import std.array : appender, uninitializedArray;
import std.stdio : stdin, stderr, File;
import std.conv : to;
import std.encoding : BOM, BOMSeq, EncodingException, getBOM;
import std.format : format;
import std.file : exists, read;
import std.path: isValidPath;

import dmd.astbase : ASTBase;
import dmd.parse : Parser;
import dparse.ast : Module;
import dparse.lexer : LexerConfig, StringCache;
import dparse.rollback_allocator : RollbackAllocator;
import dmd.astcodegen;

/// Selects where to read source text.
enum InputSource
{
	/// Read from the supplied path.
	file,
	/// Read from standard input.
	standardInput
}

unittest
{
	ubyte[] encoded = [0xEF, 0xBB, 0xBF, 'h', 'i', '!'];
	encoded.processBOM("unittest data");
	assert(encoded[] == cast(ubyte[]) "hi!");
}

version (unittest)
private BOM[] acceptedEncodings()
{
	import std.encoding : bomTable;
	import std.exception : collectException;
	import std.traits : EnumMembers;

	static bool accepted(BOM encoding)
	{
		auto bytes = bomTable[encoding].sequence.dup;
		return collectException!EncodingException(processBOM(bytes, "")) is null;
	}

	auto encodings = appender!(BOM[]);

	foreach (bom; [EnumMembers!BOM])
	{
		if (accepted(bom))
		{
			encodings.put(bom);
		}
	}

	return encodings.data;
}

unittest
{
	assert(acceptedEncodings() == [BOM.none, BOM.utf8]);
}

/// Reads source bytes and handles a leading byte order mark.
ubyte[] readFile(string fileName)
{
	if (fileName == "stdin")
	{
		return readStdin();
	}

	if (!exists(fileName))
	{
		stderr.writefln("%s does not exist", fileName);
		return [];
	}

	ubyte[] sourceCode;
	sourceCode = cast(ubyte[]) fileName.read();
	sourceCode.processBOM(fileName);
	return sourceCode;
}

private void processBOM(ref ubyte[] sourceCode, string fname)
{
	enum spec = "D-Scanner does not support %s-encoded files (%s)";
	const BOMSeq bs = sourceCode.getBOM;

	with(BOM) switch (bs.schema)
	{
	case none, utf8:
		break;
	default:
		throw new EncodingException(spec.format(bs.schema, fname));
	}

	sourceCode = sourceCode[bs.sequence.length .. $];
}

/// Reads source bytes from standard input.
ubyte[] readStdin()
{
	auto sourceCode = appender!(ubyte[])();
	ubyte[4096] buf;

	while (true)
	{
		auto b = stdin.rawRead(buf);

		if (b.length == 0)
		{
			break;
		}

		sourceCode.put(b);
	}

	auto bytes = sourceCode.data;
	bytes.processBOM("stdin");
	return bytes;
}

/// Writes complete file contents using a temporary file.
void writeFileSafe(string filename, scope const(ubyte)[] content)
{
	import std.file : copy, PreserveAttributes, remove, write;
	import std.path : baseName, buildPath, dirName;

	string tempName = buildPath(filename.dirName, "." ~ filename.baseName ~ "~");

	// FIXME: we are removing the optional BOM here
	copy(filename, tempName, PreserveAttributes.yes);
	write(filename, content);
	remove(tempName);
}

/// Expands source arguments into paths to D files.
string[] expandArgs(string[] args)
{
	import std.file : isFile, FileException, dirEntries, SpanMode;
	import std.algorithm.iteration : filter, map;
	import std.array : array;
	import std.algorithm.searching : endsWith, canFind;
	import std.path : dirSeparator;

	import std.exception : ifThrown;

	// Broken symlinks have no file type.
	bool isFileSafe(string path)
	{
		return isFile(path).ifThrown!FileException(errorHandler: false);
	}

	bool isSourceFile(string path)
	{
		const hasSourceExtension = path.endsWith(".d", ".di");
		return isFileSafe(path) && hasSourceExtension && !path.canFind(dirSeparator ~ '.');
	}

	import std.array : appender;

	auto pathsFound = appender!(string[]);

	void collectDirectory(string directory)
	{
		foreach (entry; dirEntries(directory, SpanMode.breadth))
		{
			if (isSourceFile(entry.name))
			{
				pathsFound.put(entry.name);
			}
		}
	}

	const paths = args.length == 1 ? ["."] : args[1 .. $];

	pathsFound.reserve(paths.length);

	foreach (arg; paths)
	{
		if (arg == "stdin" || isFileSafe(arg))
		{
			pathsFound.put(arg);
			continue;
		}

		collectDirectory(arg);
	}

	return pathsFound.data;
}

package bool isSubpathOf(in string potentialSubPath, in string base)
in(base.isValidPath && potentialSubPath.isValidPath)
{
	import std.path: isValidPath, relativePath;
	import std.algorithm: canFind;

	if(areSamePath(base, potentialSubPath))
	{
		return true;
	}

	const relative = relativePath(
		potentialSubPath.absoluteNormalizedPath(),
		base.absoluteNormalizedPath()
	);

	return !relative.canFind("..");
}

unittest
{
	const base = "/abc/efg";
	assert("/abc/efg/".isSubpathOf(base));
	assert("/abc/efg/hij/".isSubpathOf(base));
	assert("/abc/efg/hij/../kel".isSubpathOf(base));
	assert(!"/abc/kel".isSubpathOf(base));
	assert(!"/abc/efg/../kel".isSubpathOf(base));
}

/// Compares absolute paths after resolving relative components.
bool areSamePath(in string path1, in string path2)
in(path1.isValidPath && path2.isValidPath)
{
	return path1.absoluteNormalizedPath() == path2.absoluteNormalizedPath();
}

unittest
{
	assert(areSamePath("/abc/efg", "/abc/efg"));
	assert(areSamePath("/abc/../abc/efg", "/abc/efg"));
	assert(!areSamePath("/abc/../abc/../efg", "/abc/efg"));
}

package string absoluteNormalizedPath(in string path)
{
	import std.path: absolutePath, buildNormalizedPath;

	return path.absolutePath().buildNormalizedPath();
}

// Upstream: https://gitlab.com/basile.b/iz/-/blob/18f5c1e78a89edae9f7bd9c2d8e7e0c152f56696/import/iz/sugar.d#L1543

/// Short-circuits class member access on null. Use `unwrap` for assignment.
struct SafeAccess(M)
if (is(M == class))
{
	M m;

	@disable this();

	/// Starts a member access chain at `m`.
	this(M m)
	{
		this.m = m;
	}

	alias m this;

	/// Unprotect the class instance.
	alias unwrap = m;

	/// Allows cast to interfaces and classes inside the chain.
	auto ref as(A)() @trusted
	if (!__traits(hasMember, M, "as") && (is(A == class) || is(A == interface)))
	{
		return SafeAccess!(A)(cast(A) m);
	}

	/// Handles safe access.
	auto ref opDispatch(string member, A...)(auto ref A a)
	{
		import std.traits : ReturnType;
		alias T = typeof(__traits(getMember, m, member));

		static if (is(T == class))
		{
			return (!m || !__traits(getMember, m, member))
				? SafeAccess!T(null)
				: SafeAccess!T(__traits(getMember, m, member));
		}
		else
		{
			import std.traits : ReturnType, Parameters, isFunction;

			static if (isFunction!T)
			{
				// otherwise there's a missing return statement.
				alias R = ReturnType!T;

				static if (!is(R == void) &&
					!(is(R == class) && Parameters!T.length == 0))
						pragma(msg, __FILE__ ~ "(" ~ __LINE__.stringof ~ "): error, " ~
						"only `void function`s or `class` getters can be called without unwrap");

				static if (is(R == class))
				{
					return (m is null)
						? SafeAccess!R(null)
						: SafeAccess!R(__traits(getMember, m, member)(a));
				}
				else
				{
					if (m)
					{
						__traits(getMember, m, member)(a);
					}
				}
			}
			else
			{
				if (m)
				{
					__traits(getMember, m, member) = a;
				}
			}
		}
	}
}

/// General usage
@safe unittest
{
	final class Leaf
	{
		int value;

		void incrementBy(int amount) @safe
		{
			value += amount;
		}
	}

	final class Branch
	{
		Leaf leaf;

		this(Leaf child) @safe
		{
			leaf = child;
		}
	}

	final class Trunk
	{
		Branch branch;

		this(Branch child) @safe
		{
			branch = child;
		}
	}

	final class Root
	{
		Trunk trunk;

		this(Trunk child) @safe
		{
			trunk = child;
		}
	}

	auto tree = safeAccess(new Root(null));
	auto missingBranch = tree.trunk.branch;
	auto missingLeaf = missingBranch.leaf;
	missingLeaf.incrementBy(0xDEADBEEF);
	const Leaf leaf = missingLeaf;
	assert(leaf is null);

	tree.unwrap.trunk = new Trunk(new Branch(new Leaf));
	auto branch = tree.trunk.branch;
	auto presentLeaf = branch.leaf;
	presentLeaf.incrementBy(42);
	assert(presentLeaf.unwrap.value == 42);
}

/// Returns: A null-safe member access chain rooted at `m`.
auto ref safeAccess(M)(M m)
{
	return SafeAccess!M(m);
}

/// Returns: The dotted module name, or an empty string for a missing declaration.
const(char[]) getModuleName(ASTCodegen.ModuleDeclaration *mdptr)
{
	import std.array : array, join;

	if (mdptr is null)
	{
		return "";
	}

	import std.algorithm : map;
	ASTCodegen.ModuleDeclaration md = *mdptr;

	if (md.packages.length != 0)
	{
		auto segments = new const(char)[][md.packages.length + 1];

		foreach (index, identifier; md.packages)
		{
			segments[index] = identifier.toString();
		}

		segments[$ - 1] = md.id.toString();
		return join(segments, ".").idup;
	}

	return md.id.toString();
}

package struct TagParser
{
	StringCache cache;

	void visitFile(string fileName, File file, scope void delegate(Module, ubyte[]) visit)
	{
		auto bytes = readSizedFile(file);

		if (!bytes.length)
		{
			return;
		}

		RollbackAllocator allocator;
		visit(parse(bytes, fileName, allocator), bytes);
	}

	Module parse(ubyte[] bytes, string fileName, ref RollbackAllocator allocator)
	{
		import dparse.lexer : getTokensForParser;
		import dparse.parser : parseModule;

		static void ignoreMessage(string, size_t, size_t, string, bool) {}

		auto tokens = getTokensForParser(bytes, LexerConfig.init, &cache);
		return parseModule(tokens, fileName, &allocator, &ignoreMessage);
	}
}

package ubyte[] readSizedFile(File file)
{
	auto bytes = uninitializedArray!(ubyte[])(to!size_t(file.size));
	file.rawRead(bytes);
	return bytes;
}
