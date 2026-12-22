import std.stdio : writefln; /+
       ^^^^^^^^^ [warn]: Import of `std.stdio` is forbidden. +/

void report(int total) { writefln("Total: %s", total); }
