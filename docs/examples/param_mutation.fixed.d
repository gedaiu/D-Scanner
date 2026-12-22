int nextEven(int value)
{
	const next = value + 2;
	return next & ~1;
}
