unittest
{
	const scores = [2, 4];
	import std.algorithm : all;
	assert(scores.all!(score => score % 2 == 0));
}
