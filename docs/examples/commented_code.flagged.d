void clear(ref int count)
{
	/* writeln(count); */ /+
	^^^^^^^^^^^^^^^^^^^^^ [warn]: Comment contains code; delete it, version control remembers. +/
	count = 0;
}
