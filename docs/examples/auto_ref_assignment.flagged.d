void reset(T)(auto ref T count)
{
	count = 0; /+
	^^^^^^^^^ [warn]: Assignment to auto-ref function parameter. +/
}
