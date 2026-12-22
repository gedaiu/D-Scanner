import std.net.curl : get;

string fetch(string url)
{
	import core.time : seconds;
	import std.net.curl : HTTP;

	auto client = HTTP();
	client.operationTimeout = 2.seconds;
	return get(url, client).idup;
}
