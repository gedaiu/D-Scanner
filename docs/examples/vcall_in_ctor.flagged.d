class Queue
{
	this() { reset(); } /+
	         ^^^^^ [warn]: a virtual call inside a constructor may lead to unexpected results in the derived classes +/

	void reset() {}
}
