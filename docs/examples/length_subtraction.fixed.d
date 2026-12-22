bool hasNext(size_t index, int[] scores)
{
	return index < scores.length && index + 1 < scores.length;
}
