/// Prints the current total.
void report(int total) { import std.stdio; writeln(total); } /+
                ^^^^^ [warn]: Parameter total isn't documented in the `Params` section. +/
