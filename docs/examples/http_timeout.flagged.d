import std.net.curl : get;

string fetch(string url)
{
	return get(url).idup; /+
	       ^^^ [warn]: HTTP request `get` has no timeout; pass a connection or settings object with one. +/
}
