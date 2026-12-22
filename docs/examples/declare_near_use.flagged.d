size_t countWords(string first, string second)
{
	size_t total; /+
	       ^^^^^ [warn]: Variable `total` is declared 8 lines before its first use; the maximum is 5. +/
	import std.algorithm : splitter;
	import std.range : walkLength;

	const prefix = first.splitter.walkLength;
	const suffix = second.splitter.walkLength;

	total = prefix + suffix;
	return total;
}
