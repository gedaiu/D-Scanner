void clear(ref int count)
{
retry: /+
^^^^^ [warn]: Label "retry" is not used. +/
	count = 0;
}
