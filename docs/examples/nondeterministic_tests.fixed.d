import std.datetime;

unittest
{
	auto timestamp = DateTime(2024, 1, 1);
	assert(timestamp.year >= 2000);
}
