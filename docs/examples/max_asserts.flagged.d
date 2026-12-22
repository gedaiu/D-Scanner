import std.ascii : isHexDigit;

unittest /+
^^^^^^^^ [warn]: Unittest has 11 asserts; the maximum is 10. +/
{
	assert(isHexDigit('0'));
	assert(isHexDigit('1'));
	assert(isHexDigit('2'));
	assert(isHexDigit('3'));
	assert(isHexDigit('4'));
	assert(isHexDigit('5'));
	assert(isHexDigit('6'));
	assert(isHexDigit('7'));
	assert(isHexDigit('8'));
	assert(isHexDigit('9'));
	assert(isHexDigit('A'));
}
