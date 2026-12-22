int[] doubled(int[] scores)
{
	int[] result;
	result.reserve(scores.length);
	foreach (score; scores)
		result ~= score * 2;
	return result;
}
