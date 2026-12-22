int difference(int upper, int lower) { return upper - lower; }

int span(int lower, int upper)
{
	return difference(lower, upper); /+
	                         ^^^^^ [warn]: Argument 2 is named 'upper', but this is the name of parameter 1 +/
}
