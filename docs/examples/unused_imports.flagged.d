import std.algorithm : map, filter; /+
                       ^^^ [warn]: Imported symbol `map` is never used. +/

auto positive(int[] scores) { return scores.filter!(score => score > 0); }
