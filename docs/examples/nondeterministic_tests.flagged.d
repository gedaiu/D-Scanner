import std.datetime;

unittest
{
	auto timestamp = Clock.currTime(); /+
	                       ^^^^^^^^ [warn]: Nondeterministic `currTime` in a unittest; inject a fixed value or a seeded generator. +/
	assert(timestamp.year >= 2000);
}
