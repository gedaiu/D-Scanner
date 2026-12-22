auto doubled(int[] scores)
{
	import std.algorithm : map;
	return scores.map!(score => { return score * 2; }); /+
	                   ^^^^^^^^^^ [warn]: This lambda returns a lambda. Add parenthesis to clarify. +/
}
