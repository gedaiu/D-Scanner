int fee(int weight)
{
	if (weight < 1) return 2;
	if (weight < 5) return 4;
	if (weight < 10) return 6;
	return 8;
}
