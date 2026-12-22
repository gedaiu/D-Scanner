struct Counter
{
	int count;

	const int current() { return count; } /+
	^^^^^ [warn]: 'const' is not an attribute of the return type. Place it after the parameter list to clarify. +/
}
