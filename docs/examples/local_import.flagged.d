void report(int count)
{
	import std.stdio; /+
	       ^^^^^^^^^ [warn]: Local imports should specify the symbols being imported to avoid hiding local symbols. +/
	writeln(count);
}
