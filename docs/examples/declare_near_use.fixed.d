size_t countWords(string first, string second)
{
	import std.algorithm : splitter;
	import std.range : walkLength;

	const prefix = first.splitter.walkLength;
	const suffix = second.splitter.walkLength;

	const total = prefix + suffix;
	return total;
}
