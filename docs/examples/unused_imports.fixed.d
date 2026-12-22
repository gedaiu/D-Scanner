import std.algorithm : filter;

auto positive(int[] scores) { return scores.filter!(score => score > 0); }
