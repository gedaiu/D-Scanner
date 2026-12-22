size_t width(T)()
{
	static if (is(T == byte)) return 1;
	else if (is(T == short)) return 2; /+
	^^^^^^^ [warn]: Mismatched static if. Use 'else static if' here. +/
	else return T.sizeof;
}
