size_t width(T)()
{
	static if (is(T == byte)) return 1;
	else static if (is(T == short)) return 2;
	else return T.sizeof;
}
