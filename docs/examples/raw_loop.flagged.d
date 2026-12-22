import std.algorithm : map;
import std.array : array;

int[] doubled(int[] scores)
{
	return scores.map!(score => score * 2).array; /+
	              ^^^ [warn]: `map!` wraps a lambda in a range; write a plain loop instead. +/
}
