import std.array : array;

int total(R)(R scores)
{
	int sum;
	foreach (score; scores.array) /+
	                ^^^^^^^^^^^^ [warn]: `.array` allocates a copy only to iterate it; iterate the range directly. +/
		sum += score;
	return sum;
}
