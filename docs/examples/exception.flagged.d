void report(void delegate() save)
{
	try { save(); }
	catch (Throwable failure) { throw failure; } /+
	       ^^^^^^^^^ [warn]: Catching Error or Throwable is almost always a bad idea. +/
}
