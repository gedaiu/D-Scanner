void sync(void delegate() flush)
{
	try { flush(); }
	catch (Exception error) {} /+
	^^^^^ [warn]: Catch swallows the exception. +/
}
