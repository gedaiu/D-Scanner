struct Ones
{
	bool empty() { return false; } /+
	^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Use `enum bool empty = false;` to define an infinite range. +/
	int front() { return 1; }
	void popFront() {}
}
