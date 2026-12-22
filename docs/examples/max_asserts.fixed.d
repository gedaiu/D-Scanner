import std.ascii : isHexDigit;
import std.algorithm : all;

unittest
{
	assert("0123456789A".all!isHexDigit);
}
