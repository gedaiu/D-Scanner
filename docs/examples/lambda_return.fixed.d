auto doubled(int[] scores)
{
	import std.algorithm : map;
	return scores.map!(score => score * 2);
}
