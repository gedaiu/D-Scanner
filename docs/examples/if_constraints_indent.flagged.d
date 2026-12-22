int twice(T)(T value)
	if (is(T == int)) /+
^^^ [warn]: If constraints should have the same indentation as the function +/
{
	return value * 2;
}
