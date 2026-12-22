int nextEven(int value)
{
	value += 2; /+
	^^^^^ [warn]: Parameter `value` is reassigned; use a local variable instead. +/
	return value & ~1;
}
