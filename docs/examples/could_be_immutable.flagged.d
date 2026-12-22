int nextBatch(int count)
{
	int doubled = count * 2; /+
	    ^^^^^^^ [warn]: Variable doubled is never modified and could have been declared const or immutable. +/
	return doubled + 1;
}
