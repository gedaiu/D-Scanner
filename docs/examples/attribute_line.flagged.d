int twice(int value)
pure @safe /+
^^^^ [warn]: Put the function attributes on the line of its parameter list. +/
{
	return value * 2;
}
