void report(void delegate() save)
{
	try { save(); }
	catch (Exception failure) { throw failure; }
}
